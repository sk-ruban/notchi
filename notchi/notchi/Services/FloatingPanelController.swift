import AppKit
import Observation
import SwiftUI

/// Owns the floating panel: whether it's showing, whether it can be dragged, and how see-through it is.
/// All three survive relaunches, and AppKit remembers where the person last left the window.
@MainActor
@Observable
final class FloatingPanelController {
    static let shared = FloatingPanelController()
    static let opacityOptions: [Double] = [1, 0.85, 0.7, 0.5, 0.3]
    static let minimumOpacity = 0.3
    static let screenMargin: CGFloat = 16
    // Replaced by the content's own size on its first layout.
    static let placeholderSize = CGSize(width: 440, height: 480)

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let frameAutosaveName: String?
    @ObservationIgnored private(set) var panel: NSPanel?

    private(set) var isVisible = false
    private(set) var isLocked: Bool
    private(set) var opacity: Double

    /// Tests pass a nil autosave name so they never overwrite the position saved in the app's own defaults.
    init(defaults: UserDefaults = .standard, frameAutosaveName: String? = FloatingPanel.frameAutosaveName) {
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        isLocked = defaults.bool(forKey: AppSettings.floatingPanelLockedKey)
        opacity = Self.clampedOpacity(defaults.object(forKey: AppSettings.floatingPanelOpacityKey) as? Double ?? 1)
    }

    /// Reopens the floating panel when it was showing at the last quit.
    func restoreIfNeeded() {
        guard defaults.bool(forKey: AppSettings.floatingPanelVisibleKey) else { return }
        show()
    }

    func show() {
        let panel = panel ?? makePanel()
        applyLock(to: panel)
        panel.alphaValue = opacity
        panel.orderFrontRegardless()
        isVisible = true
        defaults.set(true, forKey: AppSettings.floatingPanelVisibleKey)
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
        defaults.set(false, forKey: AppSettings.floatingPanelVisibleKey)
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

    private func makePanel() -> NSPanel {
        let visibleFrame = NSScreen.main?.visibleFrame ?? CGRect(origin: .zero, size: Self.placeholderSize)
        let panel = FloatingPanel(contentRect: Self.defaultFrame(size: Self.placeholderSize, in: visibleFrame))
        if let frameAutosaveName {
            panel.setFrameUsingName(frameAutosaveName)
            panel.setFrameAutosaveName(frameAutosaveName)
        }

        let hostingView = NSHostingView(rootView: FloatingPanelContentView(controller: self))
        // The panel follows the content's size through contentSizeDidChange, not Auto Layout.
        hostingView.sizingOptions = []
        panel.contentView = hostingView

        self.panel = panel
        return panel
    }

    private func applyLock(to panel: NSPanel) {
        panel.isMovable = !isLocked
        panel.isMovableByWindowBackground = !isLocked
    }
}
