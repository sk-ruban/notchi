import AppKit
import Observation
import SwiftUI

/// Owns the floating panel: whether it's showing, whether it can be dragged, how see-through and how big it is.
/// All four survive relaunches, and AppKit remembers where the person last left the window.
/// While the notch is open the panel steps aside, so the sessions only ever show in one place.
@MainActor
@Observable
final class FloatingPanelController {
    static let shared = FloatingPanelController()
    static let opacityOptions: [Double] = [1, 0.85, 0.7, 0.5, 0.3]
    static let minimumOpacity = 0.3
    static let zoomRange: ClosedRange<Double> = 0.8...1.4
    // Dragging the grip to within this of the natural size lands exactly on it, where text is sharpest.
    static let naturalZoomSnap = 0.03
    // The gap left to the screen's edges, both where the panel first opens and where it snaps to.
    static let screenMargin: CGFloat = 12
    // How close to an edge of the screen a dropped panel has to be for that edge to pull it in.
    static let snapDistance: CGFloat = 24
    // Only used if the content can't be measured before the panel opens; its first layout then replaces it.
    static let placeholderSize = CGSize(width: 440, height: 480)

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let frameAutosaveName: String?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    // How long the fade of the notch swap and the settle of a snap take.
    @ObservationIgnored private let animationDuration: TimeInterval
    @ObservationIgnored private let isMouseButtonDown: @MainActor () -> Bool
    @ObservationIgnored private let screens: @MainActor () -> [(frame: CGRect, visibleFrame: CGRect)]
    @ObservationIgnored private var fadeGeneration = 0
    @ObservationIgnored private var dragWatch: Task<Void, Never>?
    @ObservationIgnored private var isSnapping = false
    @ObservationIgnored private var isNotchExpanded = false
    @ObservationIgnored private var hasRestored = false
    // The content's own size, before the zoom.
    @ObservationIgnored private var naturalSize: CGSize?
    @ObservationIgnored private(set) var panel: NSPanel?

    /// True for as long as the person keeps the floating panel open, including while it steps aside.
    private(set) var isVisible = false
    /// True while the panel is out of the way of the open notch. Never saved, so quitting
    /// with the notch open still brings the panel back at the next launch.
    private(set) var isSuspended = false
    private(set) var isLocked: Bool
    private(set) var opacity: Double
    /// Scales the whole panel; 1 is the size the opened notch has.
    private(set) var zoom: Double

    /// Tests pass a nil autosave name so they never overwrite the position saved in the app's own defaults,
    /// their own notification center so only their `NotchPanelManager` reaches the panel, no animation,
    /// and a mouse button and screens of their own.
    init(
        defaults: UserDefaults = .standard,
        frameAutosaveName: String? = FloatingPanel.frameAutosaveName,
        notificationCenter: NotificationCenter = .default,
        animationDuration: TimeInterval = 0.15,
        isMouseButtonDown: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 },
        screens: @escaping @MainActor () -> [(frame: CGRect, visibleFrame: CGRect)] = {
            NSScreen.screens.map { ($0.frame, $0.visibleFrame) }
        }
    ) {
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        self.notificationCenter = notificationCenter
        self.animationDuration = animationDuration
        self.isMouseButtonDown = isMouseButtonDown
        self.screens = screens
        isLocked = defaults.bool(forKey: AppSettings.floatingPanelLockedKey)
        opacity = Self.clampedOpacity(defaults.object(forKey: AppSettings.floatingPanelOpacityKey) as? Double ?? 1)
        zoom = Self.clampedZoom(defaults.object(forKey: AppSettings.floatingPanelZoomKey) as? Double ?? 1)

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

    func setZoom(_ value: Double) {
        let clamped = Self.clampedZoom(value)
        guard clamped != zoom else { return }
        zoom = clamped
        defaults.set(zoom, forKey: AppSettings.floatingPanelZoomKey)
        fitPanelToContent()
    }

    /// The grip reports the zoom it was pressed at and how far the pointer has travelled since.
    func resize(from pressZoom: Double, draggedBy offset: CGSize) {
        guard let naturalSize else { return }
        setZoom(Self.zoom(from: pressZoom, naturalSize: naturalSize, draggedBy: offset))
    }

    /// The content reports its own size, before the zoom. The panel is fitted to it keeping the top-left corner
    /// where the person left it, so switching to the island-only view or resizing doesn't make it jump.
    func contentSizeDidChange(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        naturalSize = size
        fitPanelToContent()
    }

    private func fitPanelToContent() {
        guard let panel, let naturalSize else { return }
        let size = Self.panelSize(naturalSize: naturalSize, zoom: zoom)
        let resized = Self.frame(keepingTopLeftOf: panel.frame, size: size)
        guard resized != panel.frame else { return }
        panel.setFrame(resized, display: true)
    }

    /// Whole points, rounded up so the scaled content is never clipped by a fraction of one.
    static func panelSize(naturalSize: CGSize, zoom: Double) -> CGSize {
        CGSize(width: (naturalSize.width * zoom).rounded(.up), height: (naturalSize.height * zoom).rounded(.up))
    }

    /// The zoom a drag of the bottom-right grip asks for. The corner follows the pointer along the panel's
    /// diagonal, so the shape never changes; `offset` is positive to the right and downwards.
    static func zoom(from pressZoom: Double, naturalSize: CGSize, draggedBy offset: CGSize) -> Double {
        let width = naturalSize.width * pressZoom
        let height = naturalSize.height * pressZoom
        guard width > 0, height > 0 else { return clampedZoom(pressZoom) }
        let stretch = ((width + offset.width) * width + (height + offset.height) * height)
            / (width * width + height * height)
        let zoom = clampedZoom(pressZoom * stretch)
        return abs(zoom - 1) < naturalZoomSnap ? 1 : zoom
    }

    static func clampedZoom(_ value: Double) -> Double {
        min(zoomRange.upperBound, max(zoomRange.lowerBound, value))
    }

    static func frame(keepingTopLeftOf frame: CGRect, size: CGSize) -> CGRect {
        CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
    }

    /// The usable area of the screen the panel is mostly on.
    static func visibleFrame(
        for frame: CGRect,
        among screens: [(frame: CGRect, visibleFrame: CGRect)]
    ) -> CGRect? {
        func overlap(_ screen: CGRect) -> CGFloat {
            let shared = screen.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let screen = screens.max(by: { overlap($0.frame) < overlap($1.frame) }),
              overlap(screen.frame) > 0 else { return nil }
        return screen.visibleFrame
    }

    /// Where a panel let go at `frame` settles. Each edge within `snapDistance` of the same edge of the screen
    /// pulls the panel flush against it, less the margin, so a drop near two edges lands in the corner.
    static func snappedFrame(_ frame: CGRect, in visibleFrame: CGRect) -> CGRect {
        var origin = frame.origin
        if abs(frame.minX - visibleFrame.minX) <= snapDistance {
            origin.x = visibleFrame.minX + screenMargin
        } else if abs(frame.maxX - visibleFrame.maxX) <= snapDistance {
            origin.x = visibleFrame.maxX - screenMargin - frame.width
        }
        if abs(frame.maxY - visibleFrame.maxY) <= snapDistance {
            origin.y = visibleFrame.maxY - screenMargin - frame.height
        } else if abs(frame.minY - visibleFrame.minY) <= snapDistance {
            origin.y = visibleFrame.minY + screenMargin
        }
        return CGRect(origin: origin, size: frame.size)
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

        guard animated, animationDuration > 0 else {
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
            context.duration = animationDuration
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

    /// AppKit reports a move whenever the top-left corner changes, which a resize never does. During a drag
    /// the button is still down and nothing announces its end, so the panel waits for the button to come up.
    private func panelDidMove() {
        guard dragWatch == nil, !isSnapping else { return }
        guard isMouseButtonDown() else { return snapToNearbyEdges() }
        dragWatch = Task { [weak self] in
            while let self, self.isMouseButtonDown() {
                try? await Task.sleep(for: .milliseconds(30))
            }
            self?.dragWatch = nil
            self?.snapToNearbyEdges()
        }
    }

    private func snapToNearbyEdges() {
        guard let panel, isVisible, !isSuspended, !isLocked,
              let visibleFrame = Self.visibleFrame(for: panel.frame, among: screens()) else { return }
        let snapped = Self.snappedFrame(panel.frame, in: visibleFrame)
        guard snapped != panel.frame else { return }

        // The settle moves the panel too, and must not be taken for another drop.
        isSnapping = true
        guard animationDuration > 0 else {
            panel.setFrame(snapped, display: true)
            isSnapping = false
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(snapped, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.isSnapping = false }
        }
    }

    private func makePanel() -> NSPanel {
        let hostingView = NSHostingView(rootView: FloatingPanelContentView(controller: self))
        // Measured before the panel exists, so it opens at its real size instead of resizing on its first layout.
        let fittingSize = hostingView.fittingSize
        let contentSize = fittingSize.width > 0 && fittingSize.height > 0 ? fittingSize : Self.placeholderSize
        naturalSize = contentSize
        let size = Self.panelSize(naturalSize: contentSize, zoom: zoom)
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
        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelDidMove() }
        }

        self.panel = panel
        return panel
    }

    private func applyLock(to panel: NSPanel) {
        panel.isMovable = !isLocked
        panel.isMovableByWindowBackground = !isLocked
    }
}
