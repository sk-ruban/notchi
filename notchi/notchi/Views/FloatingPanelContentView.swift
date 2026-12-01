import SwiftUI

/// The opened notch — island, session list and activity — laid out in a window of its own.
/// It shares the session store with the notch, so both always show the same sessions.
struct FloatingPanelContentView: View {
    let controller: FloatingPanelController
    var stateMachine: NotchiStateMachine = .shared
    var panelManager: NotchPanelManager = .shared
    var haptics: HapticService = .shared
    var animationVisibility: AnimationVisibility = .shared

    @ObservedObject private var updateManager = UpdateManager.shared
    @AppStorage(AppSettings.isMutedKey) private var isMuted = false
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @State private var showingSettings = false
    @State private var settingsPath: [SettingsScreen] = []
    @State private var showingSessionActivity = false
    @State private var showingUsageDetail = false
    @State private var isActivityCollapsed = false
    @State private var hoveredSessionId: String?

    static let cornerRadius: CGFloat = 24
    static let horizontalInset: CGFloat = 19
    static let bottomInset: CGFloat = 12
    // Used when no screen geometry is known yet; close to a MacBook notch's height.
    static let fallbackHeaderHeight: CGFloat = 32
    private static let islandBadgeLeadingInset: CGFloat = 30
    private static let islandBadgeBottomInset: CGFloat = 6
    // Far enough in to sit inside the rounded corner.
    private static let resizeGripInset: CGFloat = 6

    private var sessionStore: SessionStore {
        stateMachine.sessionStore
    }

    private var panelScale: CGFloat {
        panelManager.panelScale
    }

    // Keeping the notch's header height puts the island and the list exactly where they sit in the notch.
    private var headerHeight: CGFloat {
        panelManager.notchSize.height > 0 ? panelManager.notchSize.height : Self.fallbackHeaderHeight
    }

    private var panelMode: ExpandedPanelMode {
        NotchContentView.panelMode(showGrassIsland: showGrassIsland, isActivityCollapsed: isActivityCollapsed)
    }

    private var contentWidth: CGFloat {
        NotchConstants.expandedPanelContentWidth * panelScale
    }

    private var contentHeight: CGFloat {
        NotchContentView.expandedPanelHeight(mode: panelMode, notchHeight: headerHeight) * panelScale
    }

    private var grassHeight: CGFloat {
        (NotchConstants.expandedContentHeight(notchHeight: headerHeight) * 0.3 + headerHeight) * panelScale
    }

    private var showsGrassIsland: Bool {
        NotchContentView.shouldShowGrassIsland(isExpanded: true, showingPanelSettings: showingSettings, mode: panelMode)
    }

    private var shouldShowBackButton: Bool {
        showingSettings ||
        (showingUsageDetail && panelMode != .islandOnly) ||
        (sessionStore.activeSessionCount >= 2 && showingSessionActivity)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(width: contentWidth, height: headerHeight * panelScale, alignment: .top)

            ExpandedPanelView(
                sessionStore: sessionStore,
                usageService: .shared,
                codexUsageService: .shared,
                devinUsageService: .shared,
                usageDetailProvider: nil,
                showingSettings: $showingSettings,
                settingsPath: $settingsPath,
                showingSessionActivity: $showingSessionActivity,
                showingUsageDetail: $showingUsageDetail,
                isActivityCollapsed: $isActivityCollapsed,
                hoveredSessionId: $hoveredSessionId
            )
            .frame(width: contentWidth, height: contentHeight)
        }
        .padding(.horizontal, Self.horizontalInset)
        .padding(.bottom, Self.bottomInset)
        .background {
            ZStack(alignment: .top) {
                Color.black
                if showsGrassIsland {
                    GrassIslandView(
                        sessions: sessionStore.islandSessions,
                        selectedSessionId: sessionStore.selectedSessionId,
                        hoveredSessionId: hoveredSessionId
                    )
                    .frame(height: grassHeight, alignment: .bottom)
                }
            }
        }
        .overlay(alignment: .top) {
            if showsGrassIsland {
                GrassTapOverlay(
                    sessions: sessionStore.islandSessions,
                    hoveredSessionId: $hoveredSessionId,
                    onSelectSession: selectGrassSession
                )
                .frame(height: grassHeight, alignment: .bottom)
            }
        }
        .overlay(alignment: .topLeading) {
            if showsGrassIsland, sessionStore.hiddenIslandSessionCount > 0 {
                IslandHiddenSessionsBadge(count: sessionStore.hiddenIslandSessionCount)
                    .padding(.leading, Self.islandBadgeLeadingInset)
                    .padding(.bottom, Self.islandBadgeBottomInset)
                    .frame(height: grassHeight, alignment: .bottom)
            }
        }
        .overlay(alignment: .topTrailing) {
            if showsGrassIsland {
                activityToggle
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !controller.isLocked {
                ResizeGrip(zoom: controller.zoom) { pressZoom, offset in
                    controller.resize(from: pressZoom, draggedBy: offset)
                }
                .frame(width: ResizeGrip.size, height: ResizeGrip.size)
                .padding(Self.resizeGripInset)
                .accessibilityLabel(String(localized: "Resize"))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .environment(\.panelScale, panelScale)
        // The notch panel's occlusion says nothing about this window: its sprites hold still
        // while the display sleeps or while it steps aside for the open notch.
        .environment(\.isAnimationPaused, animationVisibility.isDisplayAsleep || controller.isSuspended)
        // Number keys pressed in the open notch must not also answer a question in this hidden panel.
        .environment(\.answersQuestionShortcuts, !controller.isSuspended)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            controller.contentSizeDidChange(size)
        }
        // The zoom is a scale of the finished layout, because nothing else is uniform: the panel scale only
        // stretches the containers, while text, sprites and buttons step between two sizes and paddings stay put.
        .scaleEffect(controller.zoom, anchor: .topLeading)
        // The panel resizes around its top-left corner, so the content stays pinned there
        // instead of drifting to the centre while the window catches up with a new size.
        // No minimum, or a panel zoomed below its natural size would be pushed back out to it.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.25), value: panelMode)
        .onChange(of: sessionStore.activeSessionCount) { _, count in
            if count < 2 {
                showingSessionActivity = false
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8 * panelScale) {
            if shouldShowBackButton {
                backButton
                    .padding(.leading, 7 * panelScale)
            } else {
                PanelHeaderButton(
                    sfSymbol: controller.isLocked ? "lock.fill" : "lock.open",
                    label: controller.isLocked
                        ? String(localized: "Unlock position")
                        : String(localized: "Lock position"),
                    action: toggleLock
                )
                opacityMenu
                PanelHeaderButton(
                    sfSymbol: isMuted ? "bell.slash" : "bell",
                    label: isMuted ? String(localized: "Unmute") : String(localized: "Mute"),
                    action: toggleMute
                )
            }

            Spacer()

            if !showingSettings {
                PanelHeaderButton(
                    sfSymbol: "gearshape",
                    label: String(localized: "Settings"),
                    showsIndicator: updateManager.hasPendingUpdate,
                    action: openSettings
                )
            }
            PanelHeaderButton(
                sfSymbol: "pip.enter",
                label: String(localized: "Return to notch"),
                action: { controller.hide() }
            )
        }
        .padding(.top, NotchContentView.expandedHeaderTopPadding * panelScale)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture(), isEnabled: !controller.isLocked)
    }

    private var opacityMenu: some View {
        let buttonScale: CGFloat = panelScale > 1 ? 17 / 16 : 1
        return Menu {
            ForEach(FloatingPanelController.opacityOptions, id: \.self) { value in
                Toggle(isOn: Binding(
                    get: { abs(controller.opacity - value) < 0.001 },
                    set: { isOn in
                        if isOn { controller.setOpacity(value) }
                    }
                )) {
                    Text(value, format: .percent)
                }
            }
        } label: {
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 16 * buttonScale, weight: .medium))
                .foregroundColor(.white.opacity(0.7))
                .frame(width: PanelHeaderButton.baseSize * buttonScale, height: PanelHeaderButton.baseSize * buttonScale)
                .background(TerminalColors.subtleBackground)
                .clipShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(String(localized: "Opacity"))
    }

    private var activityToggle: some View {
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

    private func toggleLock() {
        haptics.playToggle()
        controller.setLocked(!controller.isLocked)
    }

    private func toggleMute() {
        haptics.playToggle()
        AppSettings.toggleMute()
    }

    private func openSettings() {
        haptics.playNavigationTap()
        settingsPath = []
        showingSettings = true
    }

    private func goBack() {
        if showingSettings {
            switch SettingsScreen.backAction(for: settingsPath) {
            case .popScreen:
                settingsPath.removeLast()
            case .exitSettings:
                showingSettings = false
            }
        } else if showingUsageDetail {
            showingUsageDetail = false
        } else if showingSessionActivity {
            showingSessionActivity = false
            sessionStore.clearSelectedSession()
        }
    }

    private func selectGrassSession(_ sessionId: String) {
        showingUsageDetail = false
        guard sessionStore.activeSessionCount >= 2 else {
            if let sessionKey = ProviderSessionKey(stableId: sessionId),
               let session = sessionStore.session(for: sessionKey) {
                TerminalJumpService.shared.jump(to: session)
            }
            return
        }

        if sessionStore.selectedSessionId != sessionId || !showingSessionActivity {
            haptics.playSessionSelection()
        }
        if let session = sessionStore.selectSession(matchingStableId: sessionId) {
            TerminalJumpService.shared.jump(to: session)
        }
        showingSessionActivity = true
    }
}
