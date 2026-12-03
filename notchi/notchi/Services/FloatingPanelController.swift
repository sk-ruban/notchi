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
    // True while the controller itself is moving the panel, so that is never taken for the person dropping it.
    @ObservationIgnored private var isMovingPanel = false
    @ObservationIgnored private let mouseLocation: @MainActor () -> CGPoint
    @ObservationIgnored private let monitorsCursor: Bool
    @ObservationIgnored private var cursorMonitor: EventMonitor?
    @ObservationIgnored private(set) var isTrackingCursor = false
    // In the content's own coordinates, like everything the content reports.
    @ObservationIgnored private var lockButtonFrame: CGRect?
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
    /// The corner that stays put when the panel changes size. A panel dropped against the right or the bottom
    /// edge of the screen stays against it; anywhere else it keeps its top-left corner.
    private(set) var anchor: FloatingPanelCorner
    /// Where the cursor is over the content, in the content's own coordinates, while the panel lets clicks
    /// through. A window that ignores the mouse gets no hover, so the content works its hover out from this.
    private(set) var clickThroughCursor: CGPoint?

    /// Locked and see-through, the panel is a ghost: it stays in sight, but every click, scroll and drag goes
    /// to whatever is behind it. Only the lock button still answers, so it can always be unlocked.
    var isClickThrough: Bool { isLocked && opacity < 1 }

    /// Tests pass a nil autosave name so they never overwrite the position saved in the app's own defaults,
    /// their own notification center so only their `NotchPanelManager` reaches the panel, no animation,
    /// and a mouse and screens of their own, moving the cursor themselves through `cursorDidMove()`.
    init(
        defaults: UserDefaults = .standard,
        frameAutosaveName: String? = FloatingPanel.frameAutosaveName,
        notificationCenter: NotificationCenter = .default,
        animationDuration: TimeInterval = 0.15,
        isMouseButtonDown: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 },
        screens: @escaping @MainActor () -> [(frame: CGRect, visibleFrame: CGRect)] = {
            NSScreen.screens.map { ($0.frame, $0.visibleFrame) }
        },
        mouseLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        monitorsCursor: Bool = true
    ) {
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        self.notificationCenter = notificationCenter
        self.animationDuration = animationDuration
        self.isMouseButtonDown = isMouseButtonDown
        self.screens = screens
        self.mouseLocation = mouseLocation
        self.monitorsCursor = monitorsCursor
        isLocked = defaults.bool(forKey: AppSettings.floatingPanelLockedKey)
        opacity = Self.clampedOpacity(defaults.object(forKey: AppSettings.floatingPanelOpacityKey) as? Double ?? 1)
        zoom = Self.clampedZoom(defaults.object(forKey: AppSettings.floatingPanelZoomKey) as? Double ?? 1)
        anchor = Self.storedAnchor(in: defaults) ?? .topLeft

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
        updateClickThrough()
    }

    func setOpacity(_ value: Double) {
        opacity = Self.clampedOpacity(value)
        defaults.set(opacity, forKey: AppSettings.floatingPanelOpacityKey)
        panel?.alphaValue = opacity
        updateClickThrough()
    }

    func setZoom(_ value: Double) {
        let clamped = Self.clampedZoom(value)
        guard clamped != zoom else { return }
        zoom = clamped
        defaults.set(zoom, forKey: AppSettings.floatingPanelZoomKey)
        fitPanelToContent()
    }

    /// The grip reports the zoom it was pressed at and how far the pointer has pulled it outwards since.
    func resize(from pressZoom: Double, draggedBy offset: CGSize) {
        guard let naturalSize else { return }
        setZoom(Self.zoom(from: pressZoom, naturalSize: naturalSize, draggedBy: offset))
    }

    /// The content reports its own size, before the zoom. The panel is fitted to it around its anchor,
    /// so switching to the island-only view or resizing leaves that corner where the person put it.
    func contentSizeDidChange(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        naturalSize = size
        fitPanelToContent()
    }

    /// The content reports where its lock button is, in its own coordinates.
    func lockButtonFrameDidChange(_ frame: CGRect) {
        lockButtonFrame = frame
        cursorDidMove()
    }

    /// A window can't ignore the mouse everywhere except over one button, so a click-through panel ignores it
    /// altogether and only stops for as long as the cursor is over the lock button.
    func cursorDidMove() {
        guard let panel else { return }
        guard isTrackingCursor else {
            setIgnoresMouse(false, on: panel)
            if clickThroughCursor != nil { clickThroughCursor = nil }
            return
        }

        let location = mouseLocation()
        let cursor = panel.frame.contains(location)
            ? Self.contentPoint(at: location, panelFrame: panel.frame, zoom: zoom)
            : nil
        // Until the lock button has been laid out the panel keeps answering, so there is always a way to unlock it.
        let answersClicks = lockButtonFrame.map {
            Self.isOverLockButton(location, lockButtonFrame: $0, panelFrame: panel.frame, zoom: zoom)
        } ?? true
        setIgnoresMouse(!answersClicks, on: panel)
        if clickThroughCursor != cursor { clickThroughCursor = cursor }
    }

    // Only written when it changes: a window whose flag has never been set also lets clicks through
    // its fully transparent corners, and a panel that never becomes click-through should keep that.
    private func setIgnoresMouse(_ ignores: Bool, on panel: NSPanel) {
        guard panel.ignoresMouseEvents != ignores else { return }
        panel.ignoresMouseEvents = ignores
    }

    /// A point on screen in the content's own coordinates: from the panel's top-left corner, downwards, before the zoom.
    static func contentPoint(at screenPoint: CGPoint, panelFrame: CGRect, zoom: Double) -> CGPoint {
        CGPoint(x: (screenPoint.x - panelFrame.minX) / zoom, y: (panelFrame.maxY - screenPoint.y) / zoom)
    }

    static func isOverLockButton(
        _ screenPoint: CGPoint,
        lockButtonFrame: CGRect,
        panelFrame: CGRect,
        zoom: Double
    ) -> Bool {
        panelFrame.contains(screenPoint)
            && lockButtonFrame.contains(contentPoint(at: screenPoint, panelFrame: panelFrame, zoom: zoom))
    }

    /// The cursor is only followed while the panel is on screen and letting clicks through; the rest of the time
    /// the panel takes the mouse as any window does and nothing listens to it moving.
    private func updateClickThrough() {
        let tracksCursor = isClickThrough && isVisible && !isSuspended
        if tracksCursor != isTrackingCursor {
            isTrackingCursor = tracksCursor
            if monitorsCursor { tracksCursor ? startCursorMonitor() : cursorMonitor?.stop() }
        }
        cursorDidMove()
    }

    // The panel hears nothing of the mouse while it ignores it, so the moves come from the monitors:
    // the global one while the cursor is over other apps' windows, the local one over the lock button.
    private func startCursorMonitor() {
        let monitor = cursorMonitor ?? EventMonitor(mask: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.cursorDidMove() }
        }
        cursorMonitor = monitor
        monitor.start()
    }

    private func fitPanelToContent() {
        guard let panel, let naturalSize else { return }
        let resized = Self.frame(
            resizing: panel.frame,
            to: Self.panelSize(naturalSize: naturalSize, zoom: zoom),
            anchor: anchor,
            within: Self.visibleFrame(for: panel.frame, among: screens())
        )
        guard resized != panel.frame else { return }
        // Away from the top-left anchor a resize moves the panel too, and that is not the person dropping it.
        let wasMovingPanel = isMovingPanel
        isMovingPanel = true
        panel.setFrame(resized, display: true)
        isMovingPanel = wasMovingPanel
    }

    /// Whole points, rounded up so the scaled content is never clipped by a fraction of one.
    static func panelSize(naturalSize: CGSize, zoom: Double) -> CGSize {
        CGSize(width: (naturalSize.width * zoom).rounded(.up), height: (naturalSize.height * zoom).rounded(.up))
    }

    /// The zoom a drag of the grip asks for. The grip's corner follows the pointer along the panel's diagonal,
    /// so the shape never changes; `offset` is how far the pointer has pulled the corner outwards.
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

    /// The frame after a change of size. The anchored corner stays where it is, and a panel the new size
    /// would push off the screen is brought back onto it. A panel that keeps its size is left alone,
    /// wherever it is.
    static func frame(
        resizing frame: CGRect,
        to size: CGSize,
        anchor: FloatingPanelCorner,
        within visibleFrame: CGRect?
    ) -> CGRect {
        guard size != frame.size else { return frame }
        let resized = CGRect(
            x: anchor.isRight ? frame.maxX - size.width : frame.minX,
            y: anchor.isBottom ? frame.minY : frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        guard let visibleFrame else { return resized }
        return clamped(resized, to: visibleFrame)
    }

    /// Moved the least it takes to be all on screen. A panel bigger than the screen keeps its top-left
    /// corner in sight, where its controls are.
    static func clamped(_ frame: CGRect, to visibleFrame: CGRect) -> CGRect {
        var origin = frame.origin
        origin.x = frame.width >= visibleFrame.width
            ? visibleFrame.minX
            : min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - frame.width)
        origin.y = frame.height >= visibleFrame.height
            ? visibleFrame.maxY - frame.height
            : min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - frame.height)
        return CGRect(origin: origin, size: frame.size)
    }

    /// The corner a panel sitting at `frame` holds on to: the right and the bottom edge count when the panel
    /// sits where a snap to that edge leaves it; otherwise it is the left and the top.
    static func anchor(for frame: CGRect, in visibleFrame: CGRect) -> FloatingPanelCorner {
        func isSnapped(_ edge: CGFloat, to snapped: CGFloat) -> Bool { abs(edge - snapped) < 0.5 }
        let isLeft = isSnapped(frame.minX, to: visibleFrame.minX + screenMargin)
        let isTop = isSnapped(frame.maxY, to: visibleFrame.maxY - screenMargin)
        return FloatingPanelCorner(
            isRight: !isLeft && isSnapped(frame.maxX, to: visibleFrame.maxX - screenMargin),
            isBottom: !isTop && isSnapped(frame.minY, to: visibleFrame.minY + screenMargin)
        )
    }

    private static func storedAnchor(in defaults: UserDefaults) -> FloatingPanelCorner? {
        defaults.string(forKey: AppSettings.floatingPanelAnchorKey).flatMap(FloatingPanelCorner.init(rawValue:))
    }

    private func setAnchor(_ corner: FloatingPanelCorner) {
        defaults.set(corner.rawValue, forKey: AppSettings.floatingPanelAnchorKey)
        guard corner != anchor else { return }
        anchor = corner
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
        updateClickThrough()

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

    /// AppKit reports every change of the panel's top-left corner as a move. During a drag the button
    /// is still down and nothing announces its end, so the panel waits for the button to come up.
    private func panelDidMove() {
        guard dragWatch == nil, !isMovingPanel else { return }
        guard isMouseButtonDown() else { return settleAfterDrop() }
        dragWatch = Task { [weak self] in
            while let self, self.isMouseButtonDown() {
                try? await Task.sleep(for: .milliseconds(30))
            }
            self?.dragWatch = nil
            self?.settleAfterDrop()
        }
    }

    /// Where the panel is let go decides both where it settles and which corner it holds on to from then on,
    /// so dragging it away from the edges gives it its top-left anchor back.
    private func settleAfterDrop() {
        guard let panel, isVisible, !isSuspended, !isLocked,
              let visibleFrame = Self.visibleFrame(for: panel.frame, among: screens()) else { return }
        let snapped = Self.snappedFrame(panel.frame, in: visibleFrame)
        setAnchor(Self.anchor(for: snapped, in: visibleFrame))
        guard snapped != panel.frame else { return }

        isMovingPanel = true
        guard animationDuration > 0 else {
            panel.setFrame(snapped, display: true)
            isMovingPanel = false
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(snapped, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.isMovingPanel = false }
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
        // Forced, the frame comes back exactly as it was saved, so the size the content has now can be
        // fitted around the corner the panel was holding on to and not always around its top-left one.
        if let frameAutosaveName, panel.setFrameUsingName(frameAutosaveName, force: true) {
            let saved = panel.frame
            let screen = Self.visibleFrame(for: saved, among: screens())
            adoptAnchorIfNeverSet(for: saved, in: screen)
            panel.setFrame(Self.frame(resizing: saved, to: size, anchor: anchor, within: screen), display: false)
        } else {
            adoptAnchorIfNeverSet(for: panel.frame, in: visibleFrame)
        }
        if let frameAutosaveName {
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

    /// A panel that has never been dropped has no anchor saved yet: one opening for the first time,
    /// which starts out against the right edge, or one last moved before anchors existed.
    private func adoptAnchorIfNeverSet(for frame: CGRect, in visibleFrame: CGRect?) {
        guard Self.storedAnchor(in: defaults) == nil, let visibleFrame else { return }
        setAnchor(Self.anchor(for: frame, in: visibleFrame))
    }

    private func applyLock(to panel: NSPanel) {
        panel.isMovable = !isLocked
        panel.isMovableByWindowBackground = !isLocked
    }
}
