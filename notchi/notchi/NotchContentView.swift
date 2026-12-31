import SwiftUI

private let cornerRadiusInsets = (
    opened: (top: CGFloat(19), bottom: CGFloat(24)),
    closed: (top: CGFloat(6), bottom: CGFloat(14))
)

private enum SpriteHandoffTiming {
    static let expandAnimationDuration = 0.2
    static let collapseAnimationDuration = 0.16
    static let cleanupBufferDuration = 0.02
    // Must end within the expand cleanup delay, which is when the hidden header sprite pauses.
    static let headerSpriteFadeOutDelay = 0.05
    static let headerSpriteFadeOutDuration = 0.14
    static let headerSpriteFadeInDuration = 0.16

    static func animationDuration(for expanded: Bool) -> Double {
        expanded ? expandAnimationDuration : collapseAnimationDuration
    }

    static func cleanupDelay(for expanded: Bool) -> Duration {
        let totalMilliseconds = Int(((animationDuration(for: expanded) + cleanupBufferDuration) * 1000).rounded())
        return .milliseconds(totalMilliseconds)
    }
}

struct NotchContentView: View {
    private enum NotchSide {
        case left, right
    }

    private struct SpriteHandoff {
        enum Direction {
            case expanding
            case collapsing
        }

        let direction: Direction
        let sessionId: String
        let keepsGrassIslandRendered: Bool
    }

    struct HeaderSpriteContent: Equatable {
        let state: NotchiState
        let mirrorSeed: String
        let startedAt: Date
        let repeatsAnimation: Bool
        let scale: CGFloat
        let xOffset: CGFloat
        let hueRotation: Angle?

        init(
            state: NotchiState,
            mirrorSeed: String,
            startedAt: Date = SpriteAnimationPhase.sharedLoopAnchor,
            repeatsAnimation: Bool = true,
            scale: CGFloat = 1,
            xOffset: CGFloat = 0,
            hueRotation: Angle? = nil
        ) {
            self.state = state
            self.mirrorSeed = mirrorSeed
            self.startedAt = startedAt
            self.repeatsAnimation = repeatsAnimation
            self.scale = scale
            self.xOffset = xOffset
            self.hueRotation = hueRotation
        }
    }

    var stateMachine: NotchiStateMachine = .shared
    var panelManager: NotchPanelManager = .shared
    var usageService: ClaudeUsageService = .shared
    var codexUsageService: CodexUsageService = .shared
    var devinUsageService: DevinUsageService = .shared
    var providerStatusService: ProviderStatusService = .shared
    var usageHeadsUpService: UsageHeadsUpService = .shared
    var haptics: HapticService = .shared
    var animationVisibility: AnimationVisibility = .shared
    @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
    @ObservedObject private var updateManager = UpdateManager.shared
    @AppStorage(AppSettings.notchLeftContentKey) private var leftContentRaw = NotchSlotContent.ring.rawValue
    @AppStorage(AppSettings.notchRightContentKey) private var rightContentRaw = NotchSlotContent.latest.rawValue
    @State private var showingPanelSettings = false
    @State private var settingsPath: [SettingsScreen] = []
    @State private var t3PairingDraft = T3PairingDraft()
    @State private var showingUsageDetail = false
    @State private var usageDetailProvider: AgentProvider?
    @State private var usageDetailClaudeAccountId: String?
    @State private var showingSessionActivity = false
    @State private var openSubagentId: String?
    // Sound pickers also write this key, so read it live rather than caching it at launch.
    @AppStorage(AppSettings.isMutedKey) private var isMuted = false
    @State private var isActivityCollapsed = false
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @State private var hoveredSessionId: String?
    @State private var spriteHandoff: SpriteHandoff?
    @State private var spriteHandoffProgress: CGFloat = 0
    @State private var spriteHandoffGeneration = 0
    // Set once the expanded panel has finished fading out the collapsed header sprites.
    @State private var hasExpandedPanelSettled = false
    @State var launchGlowVisible = false
    @State var launchGlowProgress: Double = 0
    @State var isLaunchWavePreparing = false
    @State var launchWave: LaunchWave?

    private var sessionStore: SessionStore {
        stateMachine.sessionStore
    }

    private var activeSession: SessionData? {
        sessionStore.effectiveSession
    }

    static func panelMode(showGrassIsland: Bool, isActivityCollapsed: Bool) -> ExpandedPanelMode {
        if !showGrassIsland { return .compact }
        return isActivityCollapsed ? .islandOnly : .full
    }

    private var panelMode: ExpandedPanelMode {
        Self.panelMode(showGrassIsland: showGrassIsland, isActivityCollapsed: isActivityCollapsed)
    }

    private var notchSize: CGSize { panelManager.notchSize }
    private var isExpanded: Bool { panelManager.isExpanded }
    private var collapsedMode: NotchPanelManager.CollapsedMode { panelManager.collapsedMode }
    private var isCompactIdle: Bool { !isExpanded && collapsedMode == .compactIdle }
    private var leftContent: NotchSlotContent {
        NotchSlotContent(rawValue: leftContentRaw) ?? .ring
    }

    private var rightContent: NotchSlotContent {
        NotchSlotContent(rawValue: rightContentRaw) ?? .latest
    }

    private func spriteContent(for content: NotchSlotContent, side: NotchSide) -> HeaderSpriteContent? {
        let excluded = (side == .left ? rightContent : leftContent).spriteProvider
        if let session = sessionForSprite(content, excluding: excluded) {
            return HeaderSpriteContent(
                state: session.state,
                mirrorSeed: session.id,
                hueRotation: SessionColorStore.shared.spriteHueRotation(for: session)
            )
        }
        if let launchWave,
           contentAcceptsSprite(content, spriteFamily: launchWave.state.spriteFamily, excluding: excluded) {
            return HeaderSpriteContent(
                state: launchWave.state,
                mirrorSeed: "launch-wave-\(launchWave.state.spriteFamily.rawValue)",
                startedAt: launchWave.startedAt,
                repeatsAnimation: false,
                scale: LaunchWaveTiming.spriteScale,
                xOffset: LaunchWaveTiming.horizontalOffset
            )
        }
        return nil
    }

    private func sessionForSprite(_ content: NotchSlotContent, excluding excluded: AgentProvider?) -> SessionData? {
        switch content {
        case .claude: sessionStore.latestSession(for: .claude)
        case .codex: sessionStore.latestSession(for: .codex)
        case .devin: sessionStore.latestSession(for: .devin)
        case .latest: sessionStore.latestSession(excluding: excluded)
        case .nothing, .ring: nil
        }
    }

    private func contentAcceptsSprite(
        _ content: NotchSlotContent,
        spriteFamily: NotchiSpriteFamily,
        excluding excluded: AgentProvider?
    ) -> Bool {
        switch content {
        case .claude: spriteFamily == AgentProvider.claude.spriteFamily
        case .codex: spriteFamily == AgentProvider.codex.spriteFamily
        case .devin: spriteFamily == AgentProvider.devin.spriteFamily
        case .latest: spriteFamily != excluded?.spriteFamily
        case .nothing, .ring: false
        }
    }

    static func shouldRenderGrassIsland(
        isExpanded: Bool,
        showingPanelSettings: Bool,
        mode: ExpandedPanelMode,
        keepsGrassIslandRenderedForHandoff: Bool = false
    ) -> Bool {
        shouldShowGrassIsland(isExpanded: isExpanded, showingPanelSettings: showingPanelSettings, mode: mode)
            || keepsGrassIslandRenderedForHandoff
    }

    static func shouldShowGrassIsland(
        isExpanded: Bool,
        showingPanelSettings: Bool,
        mode: ExpandedPanelMode
    ) -> Bool {
        isExpanded && !showingPanelSettings && mode != .compact
    }

    private var shouldRenderGrassIsland: Bool {
        Self.shouldRenderGrassIsland(
            isExpanded: isExpanded,
            showingPanelSettings: showingPanelSettings,
            mode: panelMode,
            keepsGrassIslandRenderedForHandoff: spriteHandoff?.keepsGrassIslandRendered == true
        )
    }

    private var shouldShowGrassIsland: Bool {
        Self.shouldShowGrassIsland(
            isExpanded: isExpanded,
            showingPanelSettings: showingPanelSettings,
            mode: panelMode
        )
    }

    private var collapsedHoverHorizontalInset: CGFloat {
        !isExpanded && panelManager.isCollapsedHovered
            ? NotchPanelManager.collapsedHoverHorizontalInset
            : 0
    }

    private var collapsedHoverBottomInset: CGFloat {
        !isExpanded && panelManager.isCollapsedHovered
            ? NotchPanelManager.collapsedHoverBottomInset
            : 0
    }

    private var panelAnimation: Animation {
        isExpanded
            ? .spring(response: 0.5, dampingFraction: 0.78)
            : .spring(response: 0.36, dampingFraction: 0.88)
    }

    private var headsUpAnimation: Animation {
        visibleHeadsUp == nil
            ? .spring(response: 0.36, dampingFraction: 0.88)
            : .spring(response: 0.5, dampingFraction: 0.78)
    }

    private var collapsedHoverAnimation: Animation {
        panelManager.isCollapsedHovered
            ? .spring(response: 0.36, dampingFraction: 0.74)
            : .spring(response: 0.28, dampingFraction: 0.96)
    }

    private var expandedChromeTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(y: -12)
                .combined(with: .opacity)
                .animation(.easeOut(duration: 0.22).delay(0.08)),
            removal: .offset(y: -6)
                .combined(with: .opacity)
                .animation(.easeIn(duration: 0.12))
        )
    }

    private var expandedHeaderTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(y: -8)
                .combined(with: .opacity)
                .animation(.easeOut(duration: 0.2).delay(0.12)),
            removal: .offset(y: -4)
                .combined(with: .opacity)
                .animation(.easeIn(duration: 0.1))
        )
    }

    private var collapsedHeaderSpriteVisibilityAnimation: Animation {
        isExpanded
            ? .easeOut(duration: SpriteHandoffTiming.headerSpriteFadeOutDuration).delay(SpriteHandoffTiming.headerSpriteFadeOutDelay)
            : .easeOut(duration: SpriteHandoffTiming.headerSpriteFadeInDuration)
    }

    private var collapsedHeaderSpriteScale: CGFloat {
        let hoverScale: CGFloat = !isExpanded && panelManager.isCollapsedHovered ? 1.08 : 1
        return hoverScale * Self.headerSpriteFitScale(
            notchHeight: notchSize.height,
            screenHasNotch: panelManager.screenHasNotch
        )
    }

    static func headerSpriteFitScale(notchHeight: CGFloat, screenHasNotch: Bool) -> CGFloat {
        guard !screenHasNotch else { return 1 }
        let referenceNotchHeight: CGFloat = 38
        let minimumScale: CGFloat = 0.8
        return min(1, max(minimumScale, notchHeight / referenceNotchHeight))
    }

    private static let nonNotchHeaderSpriteWidth: CGFloat = 32
    private static let nonNotchHeaderSpriteSpacing: CGFloat = 2

    static func nonNotchSpriteStripWidth(
        notchSize: CGSize,
        leftContent: NotchSlotContent,
        rightContent: NotchSlotContent
    ) -> CGFloat {
        guard notchSize.width > 0 else { return 0 }
        let sideWidth = max(0, notchSize.height - 12) + 24
        let headerRowWidth = notchSize.width + sideWidth - cornerRadiusInsets.closed.top
        let hasRing = leftContent == .ring || rightContent == .ring
        return max(0, hasRing ? headerRowWidth - sideWidth : headerRowWidth)
    }

    static func nonNotchHeaderSpriteCapacity(availableWidth: CGFloat) -> Int {
        guard availableWidth >= nonNotchHeaderSpriteWidth else { return 0 }
        let stride = nonNotchHeaderSpriteWidth + nonNotchHeaderSpriteSpacing
        let rawCapacity = Int(floor((availableWidth + nonNotchHeaderSpriteSpacing) / stride))
        return min(SessionStore.islandSessionLimit, max(0, rawCapacity))
    }

    static func nonNotchHeaderSessions(
        from sessions: [SessionData],
        selected: ProviderSessionKey? = nil,
        screenHasNotch: Bool,
        leftContent: NotchSlotContent,
        rightContent: NotchSlotContent,
        notchSize: CGSize
    ) -> [SessionData] {
        guard !screenHasNotch else { return [] }
        guard leftContent.isSprite || rightContent.isSprite else { return [] }

        let eligibleSessions: [SessionData]
        if leftContent == .latest || rightContent == .latest {
            eligibleSessions = sessions
        } else {
            let allowedProviders = Set([leftContent.spriteProvider, rightContent.spriteProvider].compactMap { $0 })
            eligibleSessions = sessions.filter { allowedProviders.contains($0.provider) }
        }

        guard eligibleSessions.count >= 2 else { return [] }

        let availableWidth = nonNotchSpriteStripWidth(
            notchSize: notchSize,
            leftContent: leftContent,
            rightContent: rightContent
        )
        let capacity = nonNotchHeaderSpriteCapacity(availableWidth: availableWidth)
        guard capacity >= 2 else { return [] }

        return SessionStore.islandSessions(from: eligibleSessions, selected: selected, limit: capacity)
    }

    private var collapsedHeaderSpriteOffsetX: CGFloat {
        let baseOffset: CGFloat = 15
        guard !isExpanded && panelManager.isCollapsedHovered else { return baseOffset }
        return baseOffset + 6
    }

    private var collapsedHeaderSpriteOffsetY: CGFloat {
        let baseOffset: CGFloat = -2
        guard !isExpanded && panelManager.isCollapsedHovered else { return baseOffset }
        return baseOffset + 3
    }

    private func ringOffsetX(side: NotchSide) -> CGFloat {
        var magnitude = sideWidth / 4 + cornerRadiusInsets.closed.top
        if visibleHeadsUp != nil {
            magnitude = (headsUpWidth - headerWidth + sideWidth) / 2 - UsageHeadsUpView.spriteCenterX
        } else if !isExpanded && panelManager.isCollapsedHovered {
            magnitude += 6
        }
        return side == .left ? -magnitude : magnitude
    }

    private func spriteOffsetX(side: NotchSide) -> CGFloat {
        side == .left ? -collapsedHeaderSpriteOffsetX : collapsedHeaderSpriteOffsetX
    }

    private static let headsUpRingDiameter: CGFloat = 20

    private var collapsedUsageRingOffsetY: CGFloat {
        if visibleHeadsUp != nil { return 3 }
        return !isExpanded && panelManager.isCollapsedHovered ? 2 : -1
    }

    private var isLaunchWaveActive: Bool {
        launchWave != nil || isLaunchWavePreparing
    }

    // The faded-out header sprite stays in the tree so collapsing fades it back in unchanged,
    // but its timelines would keep ticking at full rate, so pause them.
    private var isCollapsedHeaderSpriteAnimationPaused: Bool {
        animationVisibility.isPaused || (isExpanded && hasExpandedPanelSettled)
    }

    private var collapsedHeaderSpriteVisuals: (opacity: Double, blur: CGFloat) {
        guard let activeSession, let spriteHandoff, spriteHandoff.sessionId == activeSession.id else {
            return (opacity: isExpanded ? 0 : 1, blur: 0)
        }

        let isSource = spriteHandoff.direction == .expanding
        return (
            opacity: SpriteHandoffVisuals.opacity(for: spriteHandoffProgress, isSource: isSource),
            blur: SpriteHandoffVisuals.blur(for: spriteHandoffProgress, isSource: isSource)
        )
    }

    private var sideWidth: CGFloat {
        Self.sideWidth(notchSize: notchSize)
    }

    private static func sideWidth(notchSize: CGSize) -> CGFloat {
        max(0, notchSize.height - 12) + 24
    }

    private var collapsedSpriteSession: SessionData? {
        sessionForSprite(leftContent, excluding: rightContent.spriteProvider)
            ?? sessionForSprite(rightContent, excluding: leftContent.spriteProvider)
    }

    private var ringProvider: AgentProvider {
        Self.collapsedRingProvider(
            spriteSession: collapsedSpriteSession,
            effectiveSession: activeSession,
            lastUsedProvider: AppSettings.lastUsedAgentProvider
        )
    }

    private var ringClaudeUsageService: ClaudeUsageService {
        ClaudeUsageServices.shared.service(forSession: collapsedSpriteSession ?? activeSession) ?? usageService
    }

    private var ringIsStale: Bool {
        switch ringProvider {
        case .claude: ringClaudeUsageService.isUsageStale
        case .codex: codexUsageService.isUsageStale
        case .devin: devinUsageService.isUsageStale
        }
    }

    private var collapsedRingContent: CollapsedRingContent? {
        Self.collapsedRingContent(
            isUsageEnabled: AppSettings.isUsageEnabled,
            provider: ringProvider,
            claudeUsage: ringClaudeUsageService.currentUsage,
            codexSessionUsage: codexUsageService.currentUsage,
            codexWeeklyUsage: codexUsageService.currentWeeklyUsage,
            codexHasUnlimitedCredits: codexUsageService.hasUnlimitedCredits,
            devinDailyUsage: devinUsageService.currentUsage,
            devinWeeklyUsage: devinUsageService.currentWeeklyUsage,
            devinHasNoQuota: devinUsageService.hasNoQuota,
            claudeIsUsingExtraUsage: ringClaudeUsageService.isUsingExtraUsage,
            claudeExtraUsage: ringClaudeUsageService.currentExtraUsage,
            claudeExtraUsageIsHeldOver: ringClaudeUsageService.isWeeklyUsageHeldOver
        )
    }

    private var visibleHeadsUp: UsageLimit? {
        isExpanded ? nil : usageHeadsUpService.current
    }

    private var canPresentHeadsUp: Bool {
        !isExpanded && !panelManager.isHiddenForFullScreen && !isLaunchWaveActive && !launchGlowVisible
    }

    private var watchedUsageLimits: [UsageLimit] {
        let accounts = ClaudeAccountStore.shared
        let owners = accounts.accounts.filter(\.isNotchiEnabled).map { account in
            ClaudeUsageOwner(
                accountId: account.id,
                name: accounts.showsAccountBadges ? account.name : nil,
                usage: ClaudeUsageServices.shared.service(for: accounts.usageAccount(for: account))
            )
        }
        return Self.watchedUsageLimits(
            claude: owners.isEmpty ? [ClaudeUsageOwner(usage: usageService)] : owners,
            codex: codexUsageService,
            devin: devinUsageService
        )
    }

    private func openUsage(for limit: UsageLimit) {
        // The alert is about usage, so it opens that even while settings keeps its place.
        closeSettings()
        isActivityCollapsed = false
        usageDetailProvider = limit.provider
        usageDetailClaudeAccountId = limit.accountId
        showingUsageDetail = true
        panelManager.expand()
    }

    private var isCollapsedRingVisible: Bool {
        (leftContent == .ring || rightContent == .ring) && collapsedRingContent != nil
    }

    private var compactContentWidth: CGFloat {
        max(0, panelManager.compactNotchRect.width - (cornerRadiusInsets.closed.bottom * 2))
    }

    private var headerWidth: CGFloat {
        Self.headerWidth(notchSize: notchSize)
    }

    private static func headerWidth(notchSize: CGSize) -> CGFloat {
        notchSize.width - cornerRadiusInsets.closed.top + sideWidth(notchSize: notchSize)
    }

    /// How wide the closed notch is drawn, up to where its top corners flare out.
    static func closedWidth(notchSize: CGSize) -> CGFloat {
        headerWidth(notchSize: notchSize) + 2 * (cornerRadiusInsets.closed.bottom - cornerRadiusInsets.closed.top)
    }

    private var headsUpWidth: CGFloat {
        max(UsageHeadsUpView.minimumWidth, headerWidth)
    }

    private var topCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.top : cornerRadiusInsets.closed.top
    }

    private var bottomCornerRadius: CGFloat {
        isExpanded || visibleHeadsUp != nil ? cornerRadiusInsets.opened.bottom : cornerRadiusInsets.closed.bottom
    }

    /// Uses the system notch curve in collapsed mode when available.
    private var notchClipShape: AnyShape {
        if !isExpanded, visibleHeadsUp == nil, let systemPath = panelManager.systemNotchPath {
            return AnyShape(SystemNotchShape(cgPath: systemPath))
        }
        return AnyShape(NotchShape(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        ))
    }

    private var grassHeight: CGFloat {
        let contentHeight = NotchConstants.expandedContentHeight(notchHeight: notchSize.height)
        return (contentHeight * 0.3 + notchSize.height) * panelManager.panelScale
    }

    private var shouldShowBackButton: Bool {
        showingPanelSettings ||
        (showingUsageDetail && panelMode != .islandOnly) ||
        isShowingSubagent ||
        (sessionStore.activeSessionCount >= 2 && showingSessionActivity)
    }

    private var isShowingSubagent: Bool {
        guard let openSubagentId,
              panelMode != .islandOnly,
              sessionStore.activeSessionCount < 2 || showingSessionActivity else { return false }
        return sessionStore.effectiveSession?.feedSubagent(id: openSubagentId) != nil
    }

    /// How long settings keeps its place while the panel is closed: enough to get a code or key from another app.
    private static let settingsReturnWindow: Duration = .seconds(5 * 60)

    static let islandOnlyPanelHeight: CGFloat = 155
    /// Keeps the outage line below the grass, which fills the rest of the island-only panel.
    static let islandOnlyOutageHeight: CGFloat = 17
    static let expandedHeaderTopPadding: CGFloat = 4

    static var expandedHeaderRowHeight: CGFloat {
        PanelHeaderButton.baseSize + expandedHeaderTopPadding
    }

    static func expandedPanelHeight(mode: ExpandedPanelMode, notchHeight: CGFloat, showsOutage: Bool = false) -> CGFloat {
        mode == .islandOnly
            ? islandOnlyPanelHeight + (showsOutage ? islandOnlyOutageHeight : 0)
            : NotchConstants.expandedContentHeight(notchHeight: notchHeight)
    }

    private var panelScale: CGFloat { panelManager.panelScale }

    private var expandedPanelHeight: CGFloat {
        let provider = ExpandedPanelView.usageContextProvider(sessionStore: sessionStore, hoveredSessionId: hoveredSessionId)
        return Self.expandedPanelHeight(
            mode: panelMode,
            notchHeight: notchSize.height,
            showsOutage: providerStatusService.outages[provider] != nil
        )
    }

    private static let islandBadgeLeadingInset: CGFloat = 30
    private static let islandBadgeBottomInset: CGFloat = 6

    private var grassIslandOpacityAnimation: Animation {
        .easeOut(duration: SpriteHandoffTiming.collapseAnimationDuration)
    }

    var body: some View {
        VStack(spacing: 0) {
            notchLayout
        }
        .padding(
            .horizontal,
            isExpanded
                ? cornerRadiusInsets.opened.top
                : cornerRadiusInsets.closed.bottom + collapsedHoverHorizontalInset
        )
        .padding(.bottom, isExpanded ? 12 : collapsedHoverBottomInset)
        .background {
            ZStack(alignment: .top) {
                Color.black
                if shouldRenderGrassIsland {
                    GrassIslandView(
                        sessions: sessionStore.islandSessions,
                        delegatesBySession: sessionStore.t3DelegatesByParentSession,
                        selectedSessionId: sessionStore.selectedSessionId,
                        hoveredSessionId: hoveredSessionId,
                        handoffSessionId: spriteHandoff?.sessionId,
                        handoffProgress: spriteHandoffProgress,
                        isHandoffCollapsing: spriteHandoff?.direction == .collapsing
                    )
                    .environment(\.panelScale, panelScale)
                    .frame(height: grassHeight, alignment: .bottom)
                    .opacity(shouldShowGrassIsland ? 1 : 0)
                    .animation(grassIslandOpacityAnimation, value: shouldShowGrassIsland)
                }
            }
        }
        .overlay(alignment: .top) {
            if shouldShowGrassIsland {
                GrassTapOverlay(
                    sessions: sessionStore.islandSessions,
                    hoveredSessionId: $hoveredSessionId,
                    handoffSessionId: spriteHandoff?.sessionId,
                    handoffProgress: spriteHandoffProgress,
                    isHandoffCollapsing: spriteHandoff?.direction == .collapsing,
                    onSelectSession: { sessionId in
                        selectGrassSession(sessionId)
                    }
                )
                .environment(\.panelScale, panelScale)
                .frame(height: grassHeight, alignment: .bottom)
            }
        }
        .overlay(alignment: .topLeading) {
            if shouldShowGrassIsland, sessionStore.hiddenIslandSessionCount > 0 {
                IslandHiddenSessionsBadge(count: sessionStore.hiddenIslandSessionCount)
                    .environment(\.panelScale, panelScale)
                    // Mirrors the activity chevron's inset, clear of the notch's rounded edge.
                    .padding(.leading, Self.islandBadgeLeadingInset)
                    .padding(.bottom, Self.islandBadgeBottomInset)
                    .frame(height: grassHeight, alignment: .bottom)
            }
        }
        .overlay(alignment: .topTrailing) {
            if shouldShowGrassIsland {
                Button(action: {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        isActivityCollapsed.toggle()
                    }
                }) {
                    Image(systemName: isActivityCollapsed ? "chevron.down" : "chevron.up")
                        .panelFont(size: 12, weight: .medium)
                        .foregroundColor(.white.opacity(0.7))
                        .padding(8 * panelScale)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isActivityCollapsed ? String(localized: "Show activity") : String(localized: "Hide activity"))
                .offset(y: grassHeight - 30)
                .padding(.trailing, 30)
            }
        }
        .clipShape(notchClipShape)
        .overlay {
            if !isExpanded && launchGlowVisible {
                LaunchIridescentGlow(
                    progress: launchGlowProgress,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    systemNotchPath: panelManager.systemNotchPath,
                    reduceMotion: accessibilityReduceMotion
                )
                .padding(-LaunchIridescentGlow.bleed)
            }
        }
        .shadow(
            color: isExpanded || visibleHeadsUp != nil
                ? .black.opacity(0.7)
                : (panelManager.isCollapsedHovered ? .black.opacity(0.3) : .clear),
            radius: 6
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(panelAnimation, value: isExpanded)
        .animation(headsUpAnimation, value: visibleHeadsUp?.id)
        .animation(.easeInOut(duration: 0.18), value: collapsedMode)
        .animation(collapsedHoverAnimation, value: panelManager.isCollapsedHovered)
        .animation(launchWavePreparationAnimation, value: isLaunchWavePreparing)
        .onAppear(perform: startLaunchGlow)
        .task {
            await startLaunchWave()
        }
        .onReceive(NotificationCenter.default.publisher(for: .notchiShouldCollapse)) { _ in
            if let activeSession, sessionStore.cancelPendingQuestion(in: activeSession.sessionKey) {
                return
            }
            panelManager.collapse()
        }
        .onChange(of: watchedUsageLimits, initial: true) { _, limits in
            usageHeadsUpService.update(limits: limits, canPresent: canPresentHeadsUp)
        }
        .onChange(of: canPresentHeadsUp) { _, canPresent in
            usageHeadsUpService.update(limits: watchedUsageLimits, canPresent: canPresent)
        }
        .onChange(of: isExpanded) { wasExpanded, expanded in
            startSpriteHandoff(
                for: expanded,
                keepsGrassIslandRendered: wasExpanded && !showingPanelSettings
            )
            updateKeyboardFocus(for: expanded)
            if !expanded {
                if !settingsKeepsPlace { closeSettings() }
                showingSessionActivity = false
                openSubagentId = nil
                showingUsageDetail = false
                usageDetailProvider = nil
                hoveredSessionId = nil
            }
        }
        .task(id: isExpanded) {
            guard !isExpanded, showingPanelSettings else { return }
            try? await Task.sleep(for: Self.settingsReturnWindow)
            if !Task.isCancelled { closeSettings() }
        }
        // However usage closes (Back, Settings, collapsing), the ring's account only applies to the next ring click.
        .onChange(of: showingUsageDetail) { _, showing in
            if !showing { usageDetailClaudeAccountId = nil }
        }
        .onChange(of: sessionStore.activeSessionCount) { _, count in
            if count < 2 {
                showingSessionActivity = false
            } else if !showingSessionActivity {
                // The session picker took over; don't reopen the subagent when it goes away.
                openSubagentId = nil
            }
        }
        .onChange(of: isCollapsedRingVisible) { _, _ in
            panelManager.refreshIdleMode()
        }
        .environment(\.isAnimationPaused, animationVisibility.isPaused)
    }

    @ViewBuilder
    private var notchLayout: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .center, spacing: 0) {
                headerRow
                    .frame(height: notchSize.height)

                if isExpanded {
                    Spacer()
                        .frame(height: notchSize.height * (panelScale - 1))

                    ExpandedPanelView(
                        sessionStore: sessionStore,
                        usageService: usageService,
                        codexUsageService: CodexUsageService.shared,
                        devinUsageService: DevinUsageService.shared,
                        usageDetailProvider: usageDetailProvider,
                        usageDetailClaudeAccountId: usageDetailClaudeAccountId,
                        showingSettings: $showingPanelSettings,
                        settingsPath: $settingsPath,
                        t3PairingDraft: $t3PairingDraft,
                        showingSessionActivity: $showingSessionActivity,
                        openSubagentId: $openSubagentId,
                        showingUsageDetail: $showingUsageDetail,
                        isActivityCollapsed: $isActivityCollapsed,
                        hoveredSessionId: $hoveredSessionId
                    )
                    .environment(\.panelScale, panelScale)
                    .frame(
                        width: NotchConstants.expandedPanelContentWidth * panelScale,
                        height: expandedPanelHeight * panelScale
                    )
                    .transition(expandedChromeTransition)
                } else if let visibleHeadsUp {
                    UsageHeadsUpView(
                        limit: visibleHeadsUp,
                        width: headsUpWidth,
                        isSpriteOnRight: leftContent != .ring && rightContent == .ring,
                        onOpen: { openUsage(for: visibleHeadsUp) }
                    )
                    .transition(expandedChromeTransition)
                }
            }

            if isExpanded {
                HStack {
                    if shouldShowBackButton {
                        backButton
                            .padding(.leading, 15 * panelScale)
                    } else {
                        HStack(spacing: 8 * panelScale) {
                            PanelHeaderButton(
                                sfSymbol: panelManager.isPinned ? "pin.fill" : "pin",
                                label: pinButtonLabel,
                                action: { panelManager.togglePin() }
                            )
                            PanelHeaderButton(
                                sfSymbol: isMuted ? "bell.slash" : "bell",
                                label: isMuted ? String(localized: "Unmute") : String(localized: "Mute"),
                                action: toggleMute
                            )
                        }
                        .padding(.leading, 12 * panelScale)
                    }
                    Spacer()
                    headerButtons
                }
                .padding(.top, Self.expandedHeaderTopPadding * panelScale)
                .padding(.horizontal, 8 * panelScale)
                .environment(\.panelScale, panelScale)
                .frame(
                    width: NotchConstants.expandedPanelContentWidth * panelScale,
                    height: Self.expandedHeaderRowHeight * panelScale,
                    alignment: .top
                )
                .transition(expandedHeaderTransition)
            }
        }
    }

    private var pinButtonLabel: String {
        panelManager.isPinned ? String(localized: "Unpin panel") : String(localized: "Pin panel")
    }

    private var headerButtons: some View {
        HStack(spacing: 8 * panelScale) {
            if !showingPanelSettings {
                PanelHeaderButton(
                    sfSymbol: "gearshape",
                    label: String(localized: "Settings"),
                    showsIndicator: updateManager.hasPendingUpdate,
                    action: {
                        haptics.playNavigationTap()
                        settingsPath = []
                        showingPanelSettings = true
                    }
                )
            } else {
                PanelHeaderButton(
                    sfSymbol: panelManager.isPinned ? "pin.fill" : "pin",
                    label: pinButtonLabel,
                    action: { panelManager.togglePin() }
                )
            }
            PanelHeaderButton(sfSymbol: "xmark", label: String(localized: "Close"), action: { panelManager.collapse() })
        }
        .padding(.trailing, 8)
    }

    private var backButton: some View {
        Button(action: goBack) {
            HStack(spacing: 5 * panelScale) {
                Image(systemName: "chevron.left")
                    .panelFont(size: 11, weight: .semibold)
                Text("Back")
                    .panelFont(size: 12, weight: .medium)
            }
            .foregroundColor(.white.opacity(0.7))
        }
        .buttonStyle(.plain)
    }

    private func goBack() {
        if showingPanelSettings {
            switch SettingsScreen.backAction(for: settingsPath) {
            case .popScreen:
                settingsPath.removeLast()
                t3PairingDraft = T3PairingDraft()
            case .exitSettings:
                closeSettings()
            }
        } else if showingUsageDetail {
            showingUsageDetail = false
            usageDetailProvider = nil
        } else if isShowingSubagent {
            openSubagentId = nil
        } else if showingSessionActivity {
            showingSessionActivity = false
            sessionStore.clearSelectedSession()
        }
    }

    /// However the panel is opened again, it comes back to the screen. The ring and the mascot are most of what shows
    /// of the closed notch, so clicking them does too; what they open is behind it.
    private var settingsKeepsPlace: Bool {
        SettingsScreen.keepsPlace(
            for: settingsPath,
            isT3Paired: !T3RemoteService.shared.status.needsPairing,
            isDevinConnected: DevinCloudService.shared.connection == .connected
        )
    }

    private func closeSettings() {
        showingPanelSettings = false
        settingsPath = []
        t3PairingDraft = T3PairingDraft()
    }

    private func selectGrassSession(_ sessionId: String) {
        showingUsageDetail = false
        usageDetailProvider = nil
        openSubagentId = nil
        guard sessionStore.activeSessionCount >= 2 else {
            if let sessionKey = ProviderSessionKey(stableId: sessionId),
               let session = sessionStore.session(for: sessionKey) {
                TerminalJumpService.shared.jump(to: session)
            }
            return
        }

        let shouldPlayHaptic = sessionStore.selectedSessionId != sessionId || !showingSessionActivity
        if shouldPlayHaptic {
            haptics.playSessionSelection()
        }

        if let session = sessionStore.selectSession(matchingStableId: sessionId) {
            TerminalJumpService.shared.jump(to: session)
        }
        showingSessionActivity = true
    }

    private var nonNotchHeaderSessions: [SessionData] {
        Self.nonNotchHeaderSessions(
            from: Array(sessionStore.sessions.values),
            selected: sessionStore.selectedSessionKey,
            screenHasNotch: panelManager.screenHasNotch,
            leftContent: leftContent,
            rightContent: rightContent,
            notchSize: notchSize
        )
    }

    @ViewBuilder
    private var headerRow: some View {
        let multiSessions = nonNotchHeaderSessions
        if isCompactIdle && launchWave == nil && !isLaunchWavePreparing {
            Color.clear
                .frame(width: compactContentWidth)
        } else if !multiSessions.isEmpty {
            nonNotchHeaderRow(sessions: multiSessions)
        } else {
            HStack(spacing: 0) {
                slotView(leftContent, side: .left)

                Color.clear
                    .frame(width: notchSize.width - cornerRadiusInsets.closed.top - sideWidth)

                slotView(rightContent, side: .right)
            }
        }
    }

    @ViewBuilder
    private func nonNotchHeaderRow(sessions: [SessionData]) -> some View {
        let stripWidth = Self.nonNotchSpriteStripWidth(
            notchSize: notchSize,
            leftContent: leftContent,
            rightContent: rightContent
        )
        HStack(spacing: 0) {
            if leftContent == .ring {
                ringSlot(side: .left)
            }

            nonNotchSpriteStrip(sessions: sessions, width: stripWidth)

            if rightContent == .ring {
                ringSlot(side: .right)
            }
        }
    }

    @ViewBuilder
    private func nonNotchSpriteStrip(sessions: [SessionData], width: CGFloat) -> some View {
        HStack(spacing: Self.nonNotchHeaderSpriteSpacing) {
            ForEach(sessions) { session in
                SessionSpriteView(
                    state: session.state,
                    isPrimarySprite: session.id == sessions.first?.id,
                    mirrorSeed: session.id
                )
                .scaleEffect(collapsedHeaderSpriteScale, anchor: .bottom)
                .offset(y: collapsedHeaderSpriteOffsetY)
                .frame(width: Self.nonNotchHeaderSpriteWidth, height: notchSize.height)
                .contentShape(Rectangle())
                .simultaneousGesture(collapsedSessionGesture(for: session))
            }
        }
        .frame(width: width, height: notchSize.height)
        .opacity(collapsedHeaderSpriteVisuals.opacity)
        .blur(radius: collapsedHeaderSpriteVisuals.blur)
        .animation(collapsedHeaderSpriteVisibilityAnimation, value: isExpanded)
        .allowsHitTesting(!isExpanded)
        .environment(\.isAnimationPaused, isCollapsedHeaderSpriteAnimationPaused)
    }

    @ViewBuilder
    private func slotView(_ content: NotchSlotContent, side: NotchSide) -> some View {
        switch content {
        case .nothing:
            Color.clear.frame(width: sideWidth)
        case .ring:
            ringSlot(side: side)
        case .latest, .claude, .codex, .devin:
            spriteSlot(content: spriteContent(for: content, side: side), side: side)
                .simultaneousGesture(collapsedSpriteGesture(for: content, side: side))
        }
    }

    private func openCollapsedSession(_ session: SessionData) {
        sessionStore.selectSession(matchingStableId: session.id)
        showingSessionActivity = true
        panelManager.expand()
    }

    private func collapsedSpriteGesture(for content: NotchSlotContent, side: NotchSide) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !isExpanded else { return }
                let excluded = (side == .left ? rightContent : leftContent).spriteProvider
                guard let session = sessionForSprite(content, excluding: excluded) else { return }
                openCollapsedSession(session)
            }
    }

    private func collapsedSessionGesture(for session: SessionData) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !isExpanded else { return }
                openCollapsedSession(session)
            }
    }

    @ViewBuilder
    private func ringSlot(side: NotchSide) -> some View {
        if let content = Self.ringContent(headsUp: visibleHeadsUp, usual: collapsedRingContent), !isLaunchWaveActive {
            let ring = UsageRingView(content: content, isStale: visibleHeadsUp == nil && ringIsStale)
            let provider = visibleHeadsUp?.provider ?? ringProvider
            ring
                .overlay(alignment: .topTrailing) {
                    if let outage = providerStatusService.outages[provider] {
                        ProviderOutageDot(outage: outage, provider: provider)
                            .padding(1.5)
                            .background(Circle().fill(.black))
                            .offset(x: 4, y: -4)
                    }
                }
                .opacity(collapsedHeaderSpriteVisuals.opacity)
                .animation(collapsedHeaderSpriteVisibilityAnimation, value: isExpanded)
                .scaleEffect(visibleHeadsUp == nil ? 1 : Self.headsUpRingDiameter / ring.diameter)
                .frame(width: sideWidth)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !isExpanded else { return }
                            if let visibleHeadsUp {
                                openUsage(for: visibleHeadsUp)
                                return
                            }
                            isActivityCollapsed = false
                            usageDetailProvider = ringProvider
                            usageDetailClaudeAccountId = ClaudeUsageServices.shared.account(forSession: collapsedSpriteSession ?? activeSession)?.id
                            showingUsageDetail = true
                            panelManager.expand()
                        }
                )
                .scaleEffect(collapsedHeaderSpriteScale, anchor: .bottom)
                .offset(x: ringOffsetX(side: side), y: collapsedUsageRingOffsetY)
        } else {
            Color.clear.frame(width: sideWidth)
        }
    }

    @ViewBuilder
    private func spriteSlot(content: HeaderSpriteContent?, side: NotchSide) -> some View {
        if let content {
            SessionSpriteView(
                state: content.state,
                isPrimarySprite: true,
                mirrorSeed: content.mirrorSeed,
                animationStartDate: content.startedAt,
                repeatsAnimation: content.repeatsAnimation
            )
            // The sprite's layer lets clicks through, so its frame catches them for the slot's gesture.
            .contentShape(Rectangle())
            .modifier(SpriteHueRotation(angle: content.hueRotation))
            .scaleEffect(collapsedHeaderSpriteScale * content.scale, anchor: .bottom)
            .offset(x: content.xOffset)
            .offset(x: spriteOffsetX(side: side), y: collapsedHeaderSpriteOffsetY)
            .frame(width: sideWidth)
            // The heads-up brings its own sprite.
            .opacity(visibleHeadsUp == nil ? collapsedHeaderSpriteVisuals.opacity : 0)
            .blur(radius: collapsedHeaderSpriteVisuals.blur)
            .animation(collapsedHeaderSpriteVisibilityAnimation, value: isExpanded)
            .environment(\.isAnimationPaused, isCollapsedHeaderSpriteAnimationPaused)
        } else {
            Color.clear.frame(width: sideWidth)
        }
    }

    private func startSpriteHandoff(for expanded: Bool, keepsGrassIslandRendered: Bool) {
        spriteHandoffGeneration += 1
        let generation = spriteHandoffGeneration
        hasExpandedPanelSettled = false

        if let activeSession, panelMode != .compact {
            spriteHandoff = SpriteHandoff(
                direction: expanded ? .expanding : .collapsing,
                sessionId: activeSession.id,
                keepsGrassIslandRendered: keepsGrassIslandRendered
            )
            spriteHandoffProgress = 0

            withAnimation(.easeOut(duration: SpriteHandoffTiming.animationDuration(for: expanded))) {
                spriteHandoffProgress = 1
            }
        } else {
            spriteHandoff = nil
            spriteHandoffProgress = 0
        }

        Task { @MainActor in
            // Also outlasts the header sprite's plain fade-out when there's no handoff.
            try? await Task.sleep(for: SpriteHandoffTiming.cleanupDelay(for: expanded))
            guard generation == spriteHandoffGeneration else { return }
            spriteHandoff = nil
            spriteHandoffProgress = 0
            hasExpandedPanelSettled = expanded
        }
    }

    private func updateKeyboardFocus(for expanded: Bool) {
        guard expanded,
              let panel = NSApp.windows.first(where: { $0 is NotchPanel }) else { return }
        panel.makeKey()
    }

    private func toggleMute() {
        haptics.playToggle()
        AppSettings.toggleMute()
    }
}

#Preview {
    NotchContentView()
        .frame(width: 400, height: 200)
}
