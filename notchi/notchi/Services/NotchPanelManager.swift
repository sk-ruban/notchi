import AppKit

@MainActor
@Observable
final class NotchPanelManager {
    enum CollapsedMode: Equatable {
        case normalCollapsed
        case compactIdle
    }

    static let shared = NotchPanelManager()
    // Reference hover growth reads wider than taller, so keep the hover expansion biased horizontally.
    static let collapsedHoverHorizontalInset: CGFloat = 7.5
    static let collapsedHoverBottomInset: CGFloat = 5

    private static let compactNotchPaddingTotal: CGFloat = 16
    private static func makeCompactNotchRect(notchSize: CGSize, notchRect: CGRect) -> CGRect {
        CGRect(
            x: notchRect.midX - ((notchSize.width + compactNotchPaddingTotal) / 2),
            y: notchRect.minY,
            width: notchSize.width + compactNotchPaddingTotal,
            height: notchRect.height
        )
    }
    /// Covers the closed notch as it's drawn, so the ring and the mascot at its ends take clicks all the way across.
    static func makeNotchRect(notchSize: CGSize, screenFrame: CGRect) -> CGRect {
        let width = NotchContentView.closedWidth(notchSize: notchSize)
        return CGRect(
            x: screenFrame.midX - width / 2,
            y: screenFrame.maxY - notchSize.height,
            width: width,
            height: notchSize.height
        )
    }
    private static func makeCollapsedHoverRect(baseRect: CGRect) -> CGRect {
        CGRect(
            x: baseRect.minX - collapsedHoverHorizontalInset,
            y: baseRect.minY - collapsedHoverBottomInset,
            width: baseRect.width + (collapsedHoverHorizontalInset * 2),
            height: baseRect.height + collapsedHoverBottomInset
        )
    }

    private let notificationCenter: NotificationCenter
    private let userDefaults: UserDefaults
    private let hoverExitDelay: Duration
    private let hoverExpandDelay: Duration
    private let hoverCollapseDelay: Duration
    private let isTextEditingActive: @MainActor () -> Bool
    private let activeSessionCountProvider: @MainActor () -> Int
    private let collapsedRingVisibleProvider: @MainActor () -> Bool
    private let fullScreenAppShowingProvider: @MainActor () -> Bool
    private let mouseLocationProvider: @MainActor () -> CGPoint
    private let collapsedHoverEnterFeedback: @MainActor () -> Void
    private let pinToggleFeedback: @MainActor () -> Void

    private var observerTokens: [NSObjectProtocol] = []
    private var cachedShouldUseCompactIdle = false
    private var observedShowSpriteWhenIdle = false
    private var pendingHoverExitTask: Task<Void, Never>?
    private var pendingHoverExpandTask: Task<Void, Never>?
    private var pendingHoverCollapseTask: Task<Void, Never>?
    private var hasCursorEnteredExpandedPanel = false
    private var mouseDownMonitor: EventMonitor?

    private(set) var isExpanded = false
    private(set) var isPinned = false
    private(set) var isCollapsedHovered = false
    private(set) var isHiddenForFullScreen = false
    private(set) var collapsedMode: CollapsedMode = .normalCollapsed
    private(set) var notchSize: CGSize = .zero
    private(set) var screenHasNotch = false
    private(set) var notchRect: CGRect = .zero
    private(set) var compactNotchRect: CGRect = .zero
    private(set) var panelRect: CGRect = .zero
    private(set) var panelScale: CGFloat = 1
    private(set) var visibleScreenHeight: CGFloat = 0
    /// The exact notch shape from the system bezel path, or nil if unavailable
    private(set) var systemNotchPath: CGPath?

    private var collapsedBaseRect: CGRect {
        collapsedMode == .compactIdle ? compactNotchRect : notchRect
    }

    var activeCollapsedRect: CGRect {
        isCollapsedHovered ? Self.makeCollapsedHoverRect(baseRect: collapsedBaseRect) : collapsedBaseRect
    }

    /// Covers the closed notch and the usage heads-up hanging below it.
    var headsUpRect: CGRect {
        let collapsedRect = activeCollapsedRect
        let width = max(UsageHeadsUpView.minimumWidth, collapsedRect.width)
        return CGRect(
            x: collapsedRect.midX - width / 2,
            y: collapsedRect.minY - UsageHeadsUpView.height,
            width: width,
            height: collapsedRect.height + UsageHeadsUpView.height
        )
    }

    var collapsedTrackingRect: CGRect {
        Self.makeCollapsedHoverRect(baseRect: notchRect)
    }

    init(
        notificationCenter: NotificationCenter = .default,
        userDefaults: UserDefaults = .standard,
        hoverExitDelay: Duration = .zero,
        hoverExpandDelay: Duration = .milliseconds(300),
        hoverCollapseDelay: Duration = .milliseconds(500),
        activeSessionCountProvider: @escaping @MainActor () -> Int = { SessionStore.shared.activeSessionCount },
        collapsedRingVisibleProvider: @escaping @MainActor () -> Bool = {
            guard AppSettings.isUsageEnabled,
                  AppSettings.notchLeftContent == .ring || AppSettings.notchRightContent == .ring else {
                return false
            }
            return NotchContentView.collapsedRingPercentage(
                isUsageEnabled: AppSettings.isUsageEnabled,
                provider: AppSettings.lastUsedAgentProvider,
                claudeUsage: (ClaudeUsageServices.shared.service(forSession: nil) ?? ClaudeUsageService.shared).currentUsage,
                codexSessionUsage: CodexUsageService.shared.currentUsage,
                codexWeeklyUsage: CodexUsageService.shared.currentWeeklyUsage,
                devinDailyUsage: DevinUsageService.shared.currentUsage,
                devinWeeklyUsage: DevinUsageService.shared.currentWeeklyUsage
            ) != nil
        },
        fullScreenAppShowingProvider: @escaping @MainActor () -> Bool = {
            ScreenSelector.shared.selectedScreen.map(FullScreenDetector.isFullScreenAppShowing) ?? false
        },
        mouseLocationProvider: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        isTextEditingActive: @escaping @MainActor () -> Bool = {
            (NSApp.keyWindow as? NotchPanel)?.firstResponder is NSTextView
        },
        collapsedHoverEnterFeedback: @escaping @MainActor () -> Void = { HapticService.shared.playHoverClick() },
        pinToggleFeedback: @escaping @MainActor () -> Void = { HapticService.shared.playToggle() },
        startEventMonitors: Bool = true,
        observeExternalState: Bool = true
    ) {
        self.notificationCenter = notificationCenter
        self.userDefaults = userDefaults
        self.hoverExitDelay = hoverExitDelay
        self.hoverExpandDelay = hoverExpandDelay
        self.hoverCollapseDelay = hoverCollapseDelay
        self.isTextEditingActive = isTextEditingActive
        self.activeSessionCountProvider = activeSessionCountProvider
        self.collapsedRingVisibleProvider = collapsedRingVisibleProvider
        self.fullScreenAppShowingProvider = fullScreenAppShowingProvider
        self.mouseLocationProvider = mouseLocationProvider
        self.collapsedHoverEnterFeedback = collapsedHoverEnterFeedback
        self.pinToggleFeedback = pinToggleFeedback
        self.observedShowSpriteWhenIdle = AppSettings.showSpriteWhenIdle(in: userDefaults)

        if startEventMonitors {
            setupEventMonitors()
        }
        if observeExternalState {
            setupObservers()
        }

        refreshIdleMode()
    }

    deinit {
        MainActor.assumeIsolated {
            observerTokens.forEach { notificationCenter.removeObserver($0) }
            pendingHoverExitTask?.cancel()
            pendingHoverExpandTask?.cancel()
            pendingHoverCollapseTask?.cancel()
        }
    }

    func updateGeometry(for screen: NSScreen) {
        let newNotchSize = screen.notchSize
        let screenFrame = screen.frame

        notchSize = newNotchSize
        screenHasNotch = screen.hasNotch
        systemNotchPath = screen.notchPath

        notchRect = Self.makeNotchRect(notchSize: newNotchSize, screenFrame: screenFrame)
        compactNotchRect = Self.makeCompactNotchRect(notchSize: newNotchSize, notchRect: notchRect)

        visibleScreenHeight = screen.visibleFrame.height
        panelScale = AppSettings.expandedPanelScale(in: userDefaults)
            .resolved(visibleScreenHeight: visibleScreenHeight)
            .multiplier
        SettingsLayout.scale = panelScale

        let panelSize = NotchConstants.panelSize(scale: panelScale)
        panelRect = CGRect(
            x: screenFrame.midX - panelSize.width / 2,
            y: screenFrame.maxY - panelSize.height,
            width: panelSize.width,
            height: panelSize.height
        )

        refreshIdleMode()
    }

#if DEBUG
    func setGeometryForTesting(
        notchSize: CGSize,
        notchRect: CGRect,
        panelRect: CGRect = .zero,
        systemNotchPath: CGPath? = nil
    ) {
        self.notchSize = notchSize
        self.notchRect = notchRect
        self.panelRect = panelRect
        self.systemNotchPath = systemNotchPath

        compactNotchRect = Self.makeCompactNotchRect(notchSize: notchSize, notchRect: notchRect)

        refreshIdleMode()
    }
#endif

    func expand() {
        guard !isExpanded else { return }
        cancelPendingHoverExitTask()
        cancelPendingHoverExpandTask()
        cancelPendingHoverCollapseTask()
        hasCursorEnteredExpandedPanel = false
        setCollapsedHovered(false)
        isExpanded = true
        refreshIdleMode()
        notificationCenter.post(name: .notchiPanelExpansionDidChange, object: self)
    }

    func collapse() {
        guard isExpanded else { return }
        cancelPendingHoverExitTask()
        cancelPendingHoverExpandTask()
        cancelPendingHoverCollapseTask()
        hasCursorEnteredExpandedPanel = false
        isExpanded = false
        isPinned = false
        setCollapsedHovered(false)
        refreshIdleMode()
        notificationCenter.post(name: .notchiPanelExpansionDidChange, object: self)
    }

    func toggle() {
        if isExpanded {
            collapse()
        } else {
            expand()
        }
    }

    func togglePin() {
        isPinned.toggle()
        pinToggleFeedback()
        if isPinned {
            cancelPendingHoverCollapseTask()
        }
    }

    private func handleCollapsedHoverEntered() {
        cancelPendingHoverExitTask()
        guard !isExpanded else { return }
        setCollapsedHovered(true)
    }

    func handleCollapsedHoverExited() {
        guard !isExpanded, isCollapsedHovered else { return }
        scheduleHoverExit()
    }

    func handleMouseLocationChanged(_ location: CGPoint) {
        guard !isExpanded else { return }

        let trackingRect = isCollapsedHovered ? activeCollapsedRect : collapsedBaseRect
        if trackingRect.contains(location) {
            handleCollapsedHoverEntered()
        } else {
            handleCollapsedHoverExited()
        }
    }

    /// An expanded panel stays visible, so the panel shortcut still opens it over a full-screen app.
    func refreshFullScreenHiding() {
        isHiddenForFullScreen = !isExpanded
            && AppSettings.hideInFullScreen(in: userDefaults)
            && fullScreenAppShowingProvider()

        if isHiddenForFullScreen {
            cancelPendingHoverExitTask()
            setCollapsedHovered(false)
        }
    }

    func refreshIdleMode() {
        cachedShouldUseCompactIdle = activeSessionCountProvider() == 0
            && (!AppSettings.showSpriteWhenIdle(in: userDefaults) || !collapsedRingVisibleProvider())

        if !cachedShouldUseCompactIdle {
            cancelPendingHoverExitTask()
            setCollapsedMode(.normalCollapsed)
            resyncCollapsedHoverIfNeeded()
            return
        }

        if isExpanded {
            cancelPendingHoverExitTask()
            setCollapsedMode(.compactIdle)
            return
        }

        setCollapsedMode(.compactIdle)
        resyncCollapsedHoverIfNeeded()
    }

    func refreshIdleModeIfShowSpritePreferenceChanged() {
        let current = AppSettings.showSpriteWhenIdle(in: userDefaults)
        guard current != observedShowSpriteWhenIdle else { return }
        observedShowSpriteWhenIdle = current
        refreshIdleMode()
    }

    private func setupObservers() {
        observerTokens.append(
            notificationCenter.addObserver(
                forName: .sessionStoreActiveSessionCountDidChange,
                object: SessionStore.shared,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIdleMode()
                }
            }
        )

        observerTokens.append(
            notificationCenter.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshIdleModeIfShowSpritePreferenceChanged()
                }
            }
        )
    }

    private func setupEventMonitors() {
        mouseDownMonitor = EventMonitor(mask: .leftMouseDown) { [weak self] event in
            let location = Self.screenLocation(from: event)
            Task { @MainActor in
                self?.handleMouseDown(at: location)
            }
        }
        mouseDownMonitor?.start()
    }

    private static func screenLocation(from event: NSEvent) -> CGPoint {
        if let window = event.window {
            return window.convertPoint(toScreen: event.locationInWindow)
        }
        if let cgEvent = event.cgEvent {
            return cgEvent.unflippedLocation
        }
        return NSEvent.mouseLocation
    }

    private func handleMouseDown(at location: CGPoint) {
        if isExpanded {
            if !isPinned && !panelRect.contains(location) {
                collapse()
            }
        } else if !isHiddenForFullScreen, activeCollapsedRect.contains(location) {
            expand()
        }
    }

#if DEBUG
    func handleMouseDownForTesting(at location: CGPoint) {
        handleMouseDown(at: location)
    }
#endif

    private func scheduleHoverExit() {
        cancelPendingHoverExitTask()
        if hoverExitDelay == .zero {
            setCollapsedHovered(false)
            return
        }

        pendingHoverExitTask = Task { [weak self, hoverExitDelay] in
            try? await Task.sleep(for: hoverExitDelay)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self else { return }
                guard !self.isExpanded else { return }
                self.setCollapsedHovered(false)
            }
        }
    }

    private func cancelPendingHoverExitTask() {
        pendingHoverExitTask?.cancel()
        pendingHoverExitTask = nil
    }

    private var isExpandOnHoverEnabled: Bool {
        userDefaults.bool(forKey: AppSettings.expandOnHoverKey)
    }

    private func scheduleHoverExpand() {
        guard isExpandOnHoverEnabled, !isExpanded else { return }
        cancelPendingHoverExpandTask()
        if hoverExpandDelay == .zero {
            expandFromHoverIfStillEligible()
            return
        }

        pendingHoverExpandTask = Task { [weak self, hoverExpandDelay] in
            try? await Task.sleep(for: hoverExpandDelay)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self?.expandFromHoverIfStillEligible()
            }
        }
    }

    private func expandFromHoverIfStillEligible() {
        guard isExpandOnHoverEnabled, !isExpanded, isCollapsedHovered else { return }
        guard activeCollapsedRect.contains(mouseLocationProvider()) else { return }
        expand()
    }

    private func cancelPendingHoverExpandTask() {
        pendingHoverExpandTask?.cancel()
        pendingHoverExpandTask = nil
    }

    func handleExpandedPanelHoverEntered() {
        guard isExpanded else { return }
        hasCursorEnteredExpandedPanel = true
        cancelPendingHoverCollapseTask()
    }

    func handleExpandedPanelHoverExited() {
        guard isExpanded, isExpandOnHoverEnabled, hasCursorEnteredExpandedPanel, !isPinned else { return }
        scheduleHoverCollapse()
    }

    private func scheduleHoverCollapse() {
        cancelPendingHoverCollapseTask()
        if hoverCollapseDelay == .zero {
            collapseFromHoverIfStillEligible()
            return
        }

        pendingHoverCollapseTask = Task { [weak self, hoverCollapseDelay] in
            try? await Task.sleep(for: hoverCollapseDelay)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self?.collapseFromHoverIfStillEligible()
            }
        }
    }

    private func collapseFromHoverIfStillEligible() {
        guard isExpandOnHoverEnabled, isExpanded, !isPinned else { return }
        if isTextEditingActive() {
            guard hoverCollapseDelay != .zero else { return }
            scheduleHoverCollapse()
            return
        }
        collapse()
    }

    private func cancelPendingHoverCollapseTask() {
        pendingHoverCollapseTask?.cancel()
        pendingHoverCollapseTask = nil
    }

    private func resyncCollapsedHoverIfNeeded() {
        guard isCollapsedHovered, !isExpanded else { return }
        handleMouseLocationChanged(mouseLocationProvider())
    }

    private func setCollapsedMode(_ newMode: CollapsedMode) {
        guard collapsedMode != newMode else { return }
        collapsedMode = newMode
    }

    private func setCollapsedHovered(_ newValue: Bool) {
        guard isCollapsedHovered != newValue else { return }
        isCollapsedHovered = newValue

        if newValue {
            collapsedHoverEnterFeedback()
            scheduleHoverExpand()
        } else {
            cancelPendingHoverExpandTask()
        }
    }
}

extension Notification.Name {
    static let notchiPanelExpansionDidChange = Notification.Name("notchiPanelExpansionDidChange")
}
