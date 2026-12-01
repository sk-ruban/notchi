import AppKit
import Observation
import SwiftUI

/// Owns the floating panel: whether it's showing, whether it can be dragged, and how see-through it is.
/// All three survive relaunches, and AppKit remembers where the person last left the window.
/// While the notch is open the panel steps aside, so the sessions only ever show in one place.
@MainActor
@Observable
final class FloatingPanelController {
    static let shared = FloatingPanelController()
    static let opacityOptions: [Double] = [1, 0.85, 0.7, 0.5, 0.3]
    static let minimumOpacity = 0.3
    static let screenMargin: CGFloat = 16
    // Only used if the content can't be measured before the panel opens; its first layout then replaces it.
    static let placeholderSize = CGSize(width: 440, height: 480)

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let frameAutosaveName: String?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let fadeDuration: TimeInterval
    @ObservationIgnored private var fadeGeneration = 0
    @ObservationIgnored private var isNotchExpanded = false
    @ObservationIgnored private var hasRestored = false
    @ObservationIgnored private(set) var panel: NSPanel?

    /// True for as long as the person keeps the floating panel open, including while it steps aside.
    private(set) var isVisible = false
    /// True while the panel is out of the way of the open notch. Never saved, so quitting
    /// with the notch open still brings the panel back at the next launch.
    private(set) var isSuspended = false
    private(set) var isLocked: Bool
    private(set) var opacity: Double

    /// Tests pass a nil autosave name so they never overwrite the position saved in the app's own defaults,
    /// their own notification center so only their `NotchPanelManager` reaches the panel, and no fade.
    init(
        defaults: UserDefaults = .standard,
        frameAutosaveName: String? = FloatingPanel.frameAutosaveName,
        notificationCenter: NotificationCenter = .default,
        fadeDuration: TimeInterval = 0.15
    ) {
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        self.notificationCenter = notificationCenter
        self.fadeDuration = fadeDuration
        isLocked = defaults.bool(forKey: AppSettings.floatingPanelLockedKey)
        opacity = Self.clampedOpacity(defaults.object(forKey: AppSettings.floatingPanelOpacityKey) as? Double ?? 1)

        notificationCenter.addObserver(
            forName: .notchiPanelExpansionDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let panelManager = notification.object as? NotchPanelManager else { return }
            MainActor.assumeIsolated {
                self?.notchExpansionDidChange(isExpanded: panelManager.isExpanded)
            }
        }
    }

    /// Reopens the panel that was showing at the last quit, once launch preparation has finished.
    /// Its content checks for installed hooks as it appears, and until then that check probes
    /// the shell on the main thread, which froze the launch for as long as the probe took.
    func restoreAfterLaunchPreparation() {
        notificationCenter.addObserver(
            forName: .notchiLaunchHookInstallDidFinish,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreIfNeeded() }
        }
    }

    /// Only the first call can reopen the panel, so one the person has closed since stays closed.
    func restoreIfNeeded() {
        guard !hasRestored else { return }
        hasRestored = true
        guard defaults.bool(forKey: AppSettings.floatingPanelVisibleKey) else { return }
        open(steppingAside: isNotchExpanded)
    }

    /// Asking for the panel wins over the open notch: popping out shows it before the notch has closed.
    func show() {
        open(steppingAside: false)
    }

    private func open(steppingAside: Bool) {
        let panel = panel ?? makePanel()
        applyLock(to: panel)
        isVisible = true
        isSuspended = steppingAside
        defaults.set(true, forKey: AppSettings.floatingPanelVisibleKey)
        updatePresence(animated: false)
    }

    func hide() {
        isVisible = false
        isSuspended = false
        defaults.set(false, forKey: AppSettings.floatingPanelVisibleKey)
        updatePresence(animated: false)
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        defaults.set(locked, forKey: AppSettings.floatingPanelLockedKey)
        if let panel { applyLock(to: panel) }
    }

    func setOpacity(_ value: Double) {
        opacity = Self.clampedOpacity(value)
        defaults.set(opacity, forKey: AppSettings.floatingPanelOpacityKey)
        panel?.alphaValue = opacity
    }

    /// Fits the panel to its content, keeping the top-left corner where the person left it,
    /// so switching between the session list and the island-only view doesn't make it jump.
    func contentSizeDidChange(_ size: CGSize) {
        guard let panel, size.width > 0, size.height > 0 else { return }
        let resized = Self.frame(keepingTopLeftOf: panel.frame, size: size)
        guard resized != panel.frame else { return }
        panel.setFrame(resized, display: true)
    }

    static func frame(keepingTopLeftOf frame: CGRect, size: CGSize) -> CGRect {
        CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
    }

    /// The first time it opens, the panel sits in the top-right corner, clear of the menu bar.
    static func defaultFrame(size: CGSize, in visibleFrame: CGRect) -> CGRect {
        CGRect(
            x: visibleFrame.maxX - size.width - screenMargin,
            y: visibleFrame.maxY - size.height - screenMargin,
            width: size.width,
            height: size.height
        )
    }

    static func clampedOpacity(_ value: Double) -> Double {
        min(1, max(minimumOpacity, value))
    }

    /// Opening or closing the notch never changes what is remembered for the next launch;
    /// only show() and hide() do. The panel comes back exactly where and how it was left.
    private func notchExpansionDidChange(isExpanded: Bool) {
        isNotchExpanded = isExpanded
        guard isVisible, isSuspended != isExpanded else { return }
        isSuspended = isExpanded
        updatePresence(animated: true)
    }

    /// Puts the panel on or off screen to match `isVisible` and `isSuspended`.
    /// Only the swap with the notch fades; show() and hide() take effect at once.
    private func updatePresence(animated: Bool) {
        guard let panel else { return }
        let belongsOnScreen = isVisible && !isSuspended

        guard animated, fadeDuration > 0 else {
            // Off screen it keeps the chosen opacity too, so nothing can ever order in an invisible panel.
            if belongsOnScreen {
                panel.alphaValue = opacity
                panel.orderFrontRegardless()
            } else {
                panel.orderOut(nil)
                panel.alphaValue = opacity
            }
            return
        }

        // Only a panel that already left starts from zero; one still fading out carries on from the alpha it has.
        if belongsOnScreen, !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        fadeGeneration += 1
        let generation = fadeGeneration
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            panel.animator().alphaValue = belongsOnScreen ? opacity : 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A fade cut short by a newer one still completes, so only the latest settles the panel,
                // and it settles on whatever show(), hide() or the notch asked for in the meantime.
                guard let self, generation == self.fadeGeneration else { return }
                self.updatePresence(animated: false)
            }
        }
    }

    private func makePanel() -> NSPanel {
        let hostingView = NSHostingView(rootView: FloatingPanelContentView(controller: self))
        // Measured before the panel exists, so it opens at its real size instead of resizing on its first layout.
        let fittingSize = hostingView.fittingSize
        let size = fittingSize.width > 0 && fittingSize.height > 0 ? fittingSize : Self.placeholderSize
        // From here on the panel follows the content's size through contentSizeDidChange, not Auto Layout.
        hostingView.sizingOptions = []

        let visibleFrame = NSScreen.main?.visibleFrame ?? CGRect(origin: .zero, size: size)
        let panel = FloatingPanel(contentRect: Self.defaultFrame(size: size, in: visibleFrame))
        if let frameAutosaveName {
            // A panel that can't be resized gets its saved top-left corner back and keeps the size it has now.
            panel.setFrameUsingName(frameAutosaveName)
            panel.setFrameAutosaveName(frameAutosaveName)
        }
        panel.contentView = hostingView

        self.panel = panel
        return panel
    }

    private func applyLock(to panel: NSPanel) {
        panel.isMovable = !isLocked
        panel.isMovableByWindowBackground = !isLocked
    }
}
