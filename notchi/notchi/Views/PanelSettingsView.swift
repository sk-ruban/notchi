import SwiftUI

private struct StatusBadge {
    let text: String
    let color: Color
}

enum PanelUsageBadgeState: Equatable {
    case connected
    case setup

    var text: String {
        switch self {
        case .connected:
            String(localized: "Connected")
        case .setup:
            String(localized: "Set Up")
        }
    }

    var color: Color {
        switch self {
        case .connected:
            TerminalColors.green
        case .setup:
            TerminalColors.amber
        }
    }

    static func resolve(
        isClaudeUsageConnected: Bool,
        hasActiveClaudeSession: Bool,
        hasActiveCodexSession: Bool,
        codexHooksInstalled: Bool,
        hasActiveDevinSessionWithUsage: Bool = false
    ) -> PanelUsageBadgeState {
        if isClaudeUsageConnected {
            return .connected
        }

        if hasActiveClaudeSession {
            return .setup
        }

        if hasActiveCodexSession, codexHooksInstalled {
            return .connected
        }

        if hasActiveDevinSessionWithUsage {
            return .connected
        }

        return .setup
    }
}

struct PanelSettingsView: View {
    @Binding private var path: [SettingsScreen]
    @Binding private var t3PairingDraft: T3PairingDraft
    private let sessionStore: SessionStore
    @State private var claudeHooksStatus = IntegrationCoordinator.shared.installStatus(for: .claude)
    @State private var codexHooksStatus = IntegrationCoordinator.shared.installStatus(for: .codex)
    @State private var devinHooksStatus = IntegrationCoordinator.shared.installStatus(for: .devin)
    @State private var claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
    @State private var codexHooksEnabled = AppSettings.areHooksEnabled(for: .codex)
    @State private var devinHooksEnabled = AppSettings.areHooksEnabled(for: .devin)
    @State private var areHooksExpanded = false
    @State private var failedAccountKeys: Set<String> = []
    @State private var hasHookPython = true
    @State private var isCheckingPython = false
    @State private var codexSetup: CodexHookSetup?
    @State private var isCheckingCodex = false
    @State private var isApprovingCodex = false
    @State private var codexApprovalFailed = false
    /// Keeps the setup view up after Approve, to say what to do next.
    @State private var didApproveCodex = false
    @State private var codexCheckRevision = 0
    @State private var codexCheckTask: Task<CodexHookSetup, Never>?
    @State private var emotionAnalysisStatus: StatusBadge?
    @ObservedObject private var updateManager = UpdateManager.shared
    private var usageConnected: Bool { ClaudeUsageServices.shared.isAnyAccountConnected }

    init(
        path: Binding<[SettingsScreen]> = .constant([]),
        t3PairingDraft: Binding<T3PairingDraft> = .constant(T3PairingDraft()),
        sessionStore: SessionStore? = nil
    ) {
        _path = path
        _t3PairingDraft = t3PairingDraft
        self.sessionStore = sessionStore ?? .shared
    }

    var body: some View {
        ZStack {
            if path.isEmpty {
                mainSettings
                    .transition(.asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
            }

            if let screen = path.last {
                subScreen(for: screen)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: path)
        .padding(.horizontal, SettingsLayout.panelHorizontalPadding)
        .padding(.top, SettingsLayout.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            refreshHookStatuses()
            refreshEmotionAnalysisStatus()
        }
        .onChange(of: path) { _, _ in refreshEmotionAnalysisStatus() }
        // The emotion analysis screen saves its key as it closes, after the path has already changed.
        .onChange(of: EmotionAnalysisCredentials.shared.revision) { _, _ in refreshEmotionAnalysisStatus() }
        .task(id: codexCheckRevision) {
            await checkHookPython()
            await checkCodexSetup()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if areHooksExpanded { refreshHookStatuses() }
        }
    }

    @ViewBuilder
    private func subScreen(for screen: SettingsScreen) -> some View {
        switch screen {
        case .general:
            SettingsGeneralView()
        case .appearance:
            SettingsAppearanceView()
        case .emotionAnalysis:
            EmotionAnalysisSettingsView()
        case .claudeAccount(let id):
            ClaudeAccountSettingsView(accountId: id)
        case .devinCloud:
            DevinCloudSettingsView()
        case .t3Remote:
            T3RemoteSettingsView(address: $t3PairingDraft.address, code: $t3PairingDraft.code)
        }
    }

    private var mainSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
                    navigationRow(icon: "gearshape", title: "General", screen: .general)
                    navigationRow(icon: "paintbrush", title: "Appearance", screen: .appearance)
                    Divider().background(Color.white.opacity(0.08))
                    integrationsSection
                    Divider().background(Color.white.opacity(0.08))
                    aboutSection
                }
            }
            .scrollIndicators(.never)

            Spacer()

            quitSection
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func navigationRow(icon: String, title: LocalizedStringKey, screen: SettingsScreen) -> some View {
        Button(action: { path.append(screen) }) {
            SettingsRowView(icon: icon, title: title) {
                Image(systemName: "chevron.right")
                    .panelFont(size: 9, weight: .semibold)
                    .foregroundColor(TerminalColors.dimmedText)
            }
        }
        .buttonStyle(.plain)
    }

    private var integrationsSection: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Button(action: toggleHooksExpanded) {
                SettingsRowView(assetIcon: "ProvidersBot", title: "Providers") {
                    HStack(spacing: 6) {
                        if !areHooksExpanded {
                            let status = hooksSummaryStatus()
                            statusBadge(status)
                        }
                        Image(systemName: areHooksExpanded ? "chevron.up" : "chevron.down")
                            .panelFont(size: 9, weight: .semibold)
                            .foregroundColor(TerminalColors.dimmedText)
                    }
                }
            }
            .buttonStyle(.plain)

            if areHooksExpanded {
                hooksProviderList
            }

            Button(action: connectUsage) {
                SettingsRowView(icon: "gauge.with.dots.needle.33percent", title: "Usage") {
                    let status = usageStatus()
                    statusBadge(status)
                }
            }
            .buttonStyle(.plain)

            emotionAnalysisRow
        }
    }

    private var hooksProviderList: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !hasHookPython {
                DeveloperToolsSetupView(
                    isChecking: isCheckingPython,
                    install: DeveloperTools.requestInstall,
                    recheck: refreshHookStatuses
                )
            }
            ForEach(ClaudeAccountStore.shared.accounts) { account in
                claudeAccountRow(account)
            }
            hookProviderRow(for: .codex, status: codexHooksStatus)
            if hasHookPython, codexHooksStatus == .installed, codexSetup?.readiness != .approved || didApproveCodex {
                CodexHookSetupView(
                    setup: codexSetup,
                    isChecking: isCheckingCodex,
                    hasSession: Self.hasReceivedCodexActivity(sessions: sessionStore.sortedSessions),
                    isApproving: isApprovingCodex,
                    approvalFailed: codexApprovalFailed,
                    approve: approveCodexHooks,
                    recheck: {
                        codexApprovalFailed = false
                        refreshHookStatuses()
                    }
                )
            }
            hookProviderRow(for: .devin, status: devinHooksStatus)
            devinCloudRow
            t3RemoteRow
        }
        .padding(.vertical, SettingsLayout.pickerInset)
        .background(TerminalColors.subtleBackground)
        .cornerRadius(8)
    }

    private func hookProviderRow(for provider: AgentProvider, status: AgentHookInstallStatus) -> some View {
        providerRow(
            dotColor: provider.accentColor,
            title: provider.displayName,
            detail: nil,
            badge: provider == .codex && status == .installed && hasHookPython ? codexSetupBadge() : hookProviderStatus(status),
            isOn: hooksEnabled(for: provider),
            isAvailable: status != .providerUnavailable,
            toggle: { toggleHooks(for: provider) },
            open: nil
        )
    }

    /// Cloud sessions come from Devin's API, not hooks, so the row opens its token screen and has no switch.
    private var devinCloudRow: some View {
        connectionRow(
            dotColor: AgentProvider.devin.accentColor,
            title: DevinCloudSessionInfo.providerName,
            badge: devinCloudBadge,
            screen: .devinCloud
        )
    }

    /// Threads on another Mac come from T3 Code there, so the row opens its pairing screen and has no switch.
    private var t3RemoteRow: some View {
        let badge = T3RemoteService.shared.status.badge
        return connectionRow(
            dotColor: TerminalColors.primaryText,
            title: T3RemoteThreadInfo.appName,
            detail: T3RemoteService.shared.machineName,
            badge: StatusBadge(text: badge.text, color: badge.color),
            screen: .t3Remote
        )
    }

    private func connectionRow(
        dotColor: Color,
        title: String,
        detail: String? = nil,
        badge: StatusBadge,
        screen: SettingsScreen
    ) -> some View {
        Button(action: { path.append(screen) }) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: Self.providerDotSize * SettingsLayout.scale, height: Self.providerDotSize * SettingsLayout.scale)

                HStack(spacing: 4) {
                    Text(verbatim: title)
                        .foregroundColor(TerminalColors.primaryText)
                    if let detail {
                        Text(verbatim: detail)
                            .foregroundColor(TerminalColors.secondaryText)
                    }
                }
                .panelFont(size: 11)
                .lineLimit(1)

                Spacer()

                statusBadge(badge)

                Image(systemName: "chevron.right")
                    .panelFont(size: 9, weight: .semibold)
                    .foregroundColor(TerminalColors.dimmedText)
                    .frame(width: Self.providerChevronWidth * SettingsLayout.scale)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, SettingsLayout.pickerOptionHorizontalPadding)
        .padding(.vertical, SettingsLayout.pickerOptionVerticalPadding)
    }

    private var devinCloudBadge: StatusBadge {
        switch DevinCloudService.shared.connection {
        case .connected:
            StatusBadge(text: PanelUsageBadgeState.connected.text, color: PanelUsageBadgeState.connected.color)
        case .disconnected:
            StatusBadge(text: PanelUsageBadgeState.setup.text, color: PanelUsageBadgeState.setup.color)
        case .tokenRejected:
            StatusBadge(text: String(localized: "Error"), color: TerminalColors.red)
        case .tokenUnreadable(let error):
            savedKeyBadge(for: error)
        }
    }

    private func savedKeyBadge(for error: KeychainReadError) -> StatusBadge {
        switch error {
        case .locked: StatusBadge(text: String(localized: "Locked"), color: TerminalColors.amber)
        case .notAllowed: StatusBadge(text: String(localized: "Error"), color: TerminalColors.red)
        }
    }

    /// Each Claude config folder is its own provider entry, like Codex and Devin.
    private func claudeAccountRow(_ account: ClaudeAccount) -> some View {
        let isAvailable = FileManager.default.fileExists(atPath: account.directory.path)
        let status: AgentHookInstallStatus = if !isAvailable {
            .providerUnavailable
        } else if failedAccountKeys.contains(account.key) {
            .failed
        } else {
            account.isNotchiEnabled ? .installed : .disabled
        }
        return providerRow(
            dotColor: account.color.color,
            title: AgentProvider.claude.displayName,
            detail: ClaudeAccountStore.shared.accounts.count > 1 ? account.name : nil,
            badge: hookProviderStatus(status),
            isOn: account.isNotchiEnabled,
            isAvailable: isAvailable,
            toggle: { toggleNotchi(for: account) },
            open: { path.append(.claudeAccount(id: account.id)) }
        )
    }

    /// Shared layout so every provider's dot, badge, switch and chevron column line up.
    private func providerRow(
        dotColor: Color,
        title: String,
        detail: String?,
        badge: StatusBadge,
        isOn: Bool,
        isAvailable: Bool,
        toggle: @escaping () -> Void,
        open: (() -> Void)?
    ) -> some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: Self.providerDotSize * SettingsLayout.scale, height: Self.providerDotSize * SettingsLayout.scale)

                    HStack(spacing: 4) {
                        Text(title)
                            .foregroundColor(TerminalColors.primaryText)
                        if let detail {
                            Text(detail)
                                .foregroundColor(TerminalColors.secondaryText)
                        }
                    }
                    .panelFont(size: 11)
                    .lineLimit(1)

                    Spacer()

                    statusBadge(badge)

                    // A provider that isn't installed can't be on, whatever the saved preference says.
                    ToggleSwitch(isOn: isOn && isAvailable)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isAvailable)

            Group {
                if let open {
                    Button(action: open) {
                        Image(systemName: "chevron.right")
                            .panelFont(size: 9, weight: .semibold)
                            .foregroundColor(TerminalColors.dimmedText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Account settings"))
                    .accessibilityLabel(String(localized: "Account settings"))
                } else {
                    Color.clear
                }
            }
            .frame(width: Self.providerChevronWidth * SettingsLayout.scale)
        }
        .padding(.horizontal, SettingsLayout.pickerOptionHorizontalPadding)
        .padding(.vertical, SettingsLayout.pickerOptionVerticalPadding)
    }

    private static let providerDotSize: CGFloat = 8
    private static let providerChevronWidth: CGFloat = 12

    private func toggleNotchi(for account: ClaudeAccount) {
        if ClaudeAccountStore.shared.setNotchiEnabled(!account.isNotchiEnabled, for: account) {
            failedAccountKeys.remove(account.key)
        } else {
            failedAccountKeys.insert(account.key)
        }
        claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
        claudeHooksStatus = IntegrationCoordinator.shared.installStatus(for: .claude)
    }

    private var emotionAnalysisRow: some View {
        Button(action: { path.append(.emotionAnalysis) }) {
            SettingsRowView(icon: "brain", title: "Emotion Analysis") {
                HStack(spacing: 6) {
                    if let emotionAnalysisStatus {
                        statusBadge(emotionAnalysisStatus)
                    }
                    Image(systemName: "chevron.right")
                        .panelFont(size: 9, weight: .semibold)
                        .foregroundColor(TerminalColors.dimmedText)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Button(action: handleUpdatesAction) {
                SettingsRowView(icon: "arrow.triangle.2.circlepath", title: "Check for Updates") {
                    updateStatusView
                }
            }
            .buttonStyle(.plain)

            externalLinkRow(icon: "ladybug", title: "Report an Issue", action: openIssueTracker)

            externalLinkRow(icon: "star", title: "Star on GitHub", action: openGitHubRepo)

            externalLinkRow(icon: "heart", title: "Sponsor", action: openSponsorPage)
        }
    }

    private func externalLinkRow(
        icon: String,
        title: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            SettingsRowView(icon: icon, title: title) {
                Image(systemName: "arrow.up.right")
                    .panelFont(size: 10)
                    .foregroundColor(TerminalColors.dimmedText)
            }
        }
        .buttonStyle(.plain)
    }

    private var reportedAgent: String {
        let agents = [
            (claudeHooksStatus, "Claude Code"),
            (codexHooksStatus, "Codex"),
            (devinHooksStatus, "Devin"),
        ]
        .filter { $0.0 != .providerUnavailable }
        .map(\.1)

        switch agents.count {
        case 0: return "Not sure"
        case 1: return agents[0]
        default: return "Multiple"
        }
    }

    private func openIssueTracker() {
        guard var components = URLComponents(string: "https://github.com/sk-ruban/notchi/issues/new") else { return }
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let agent = reportedAgent
        components.queryItems = [
            URLQueryItem(name: "template", value: "bug_report.yml"),
            URLQueryItem(name: "app-version", value: appVersion),
            URLQueryItem(name: "macos-version", value: osVersion),
            URLQueryItem(name: "agent", value: agent),
            URLQueryItem(name: "body", value: """
            **What went wrong?**


            **Notchi version:** \(appVersion)
            **macOS version:** \(osVersion)
            **Agent:** \(agent)
            """)
        ]
        guard let url = components.url else { return }
        NSWorkspace.shared.open(url)
    }

    private func openGitHubRepo() {
        NSWorkspace.shared.open(URL(string: "https://github.com/sk-ruban/notchi")!)
    }

    private func openSponsorPage() {
        NSWorkspace.shared.open(URL(string: "https://github.com/sponsors/sk-ruban")!)
    }

    private func openLatestReleasePage() {
        NSWorkspace.shared.open(URL(string: "https://github.com/sk-ruban/notchi/releases/latest")!)
    }

    private var quitSection: some View {
        Button(action: {
            NSApplication.shared.terminate(nil)
        }) {
            HStack {
                Image(systemName: "xmark.circle")
                    .panelFont(size: 13)
                Text("Quit Notchi")
                    .panelFont(size: 12, weight: .medium)
            }
            .foregroundColor(TerminalColors.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, SettingsLayout.quitButtonVerticalPadding)
            .padding(.horizontal, SettingsLayout.quitButtonHorizontalPadding)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(TerminalColors.red.opacity(0.1))
                    .padding(.horizontal, -SettingsLayout.quitButtonHorizontalPadding)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func connectUsage() {
        ClaudeUsageServices.shared.connectAndStartPolling()
    }

    private func toggleHooksExpanded() {
        withAnimation(.spring(response: 0.3)) {
            areHooksExpanded.toggle()
        }
        if areHooksExpanded {
            refreshHookStatuses()
        }
    }

    private func handleUpdatesAction() {
        if case .upToDate = updateManager.state {
            openLatestReleasePage()
        } else {
            updateManager.checkForUpdates()
        }
    }

    private func hooksSummaryStatus() -> StatusBadge {
        let states = availableHookStates()

        guard !states.isEmpty else {
            return StatusBadge(text: String(localized: "Unavailable"), color: TerminalColors.amber)
        }

        let enabledStates = states.filter { $0 != .disabled }
        guard !enabledStates.isEmpty else {
            return StatusBadge(text: String(localized: "Off"), color: TerminalColors.dimmedText)
        }

        if enabledStates.contains(.failed) {
            return StatusBadge(text: String(localized: "Error"), color: TerminalColors.red)
        }

        guard hasHookPython else {
            return StatusBadge(text: String(localized: "Set Up"), color: TerminalColors.amber)
        }

        if codexHooksStatus == .installed, codexSetup?.readiness != .approved {
            return codexSetupBadge(includeProvider: true)
        }

        let installedCount = enabledStates.filter { $0 == .installed }.count
        if installedCount == enabledStates.count {
            return StatusBadge(text: String(localized: "Installed"), color: TerminalColors.green)
        }

        if installedCount > 0 {
            return StatusBadge(text: String(localized: "Partial"), color: TerminalColors.amber)
        }

        return StatusBadge(text: String(localized: "Set Up"), color: TerminalColors.amber)
    }

    private func availableHookStates() -> [AgentHookInstallStatus] {
        [claudeHooksStatus, codexHooksStatus, devinHooksStatus].filter { status in
            status != .providerUnavailable
        }
    }

    private func hookProviderStatus(_ status: AgentHookInstallStatus) -> StatusBadge {
        switch status {
        case .installed where !hasHookPython:
            StatusBadge(text: String(localized: "Set Up"), color: TerminalColors.amber)
        case .installed:
            StatusBadge(text: String(localized: "Installed"), color: TerminalColors.green)
        case .notInstalled:
            StatusBadge(text: String(localized: "Install"), color: TerminalColors.amber)
        case .providerUnavailable:
            StatusBadge(text: String(localized: "Not Found"), color: TerminalColors.amber)
        case .failed:
            StatusBadge(text: String(localized: "Error"), color: TerminalColors.red)
        case .disabled:
            StatusBadge(text: String(localized: "Off"), color: TerminalColors.dimmedText)
        }
    }

    /// Whether this Mac's Codex hooks work, which a thread on another Mac doesn't show.
    static func hasReceivedCodexActivity(sessions: [SessionData]) -> Bool {
        sessions.contains { $0.provider == .codex && $0.t3RemoteThread == nil }
    }

    private func codexSetupBadge(includeProvider: Bool = false) -> StatusBadge {
        guard let codexSetup else {
            return StatusBadge(text: String(localized: "Checking…"), color: TerminalColors.dimmedText)
        }
        switch codexSetup.readiness {
        case .approved:
            return StatusBadge(text: String(localized: "Installed"), color: TerminalColors.green)
        case .needsApproval:
            return StatusBadge(
                text: includeProvider ? String(localized: "Codex Needs Approval") : String(localized: "Needs Approval"),
                color: TerminalColors.amber
            )
        case .disabled:
            return StatusBadge(text: String(localized: "Disabled in Codex"), color: TerminalColors.amber)
        case .notRegistered:
            return StatusBadge(text: String(localized: "Set Up"), color: TerminalColors.amber)
        case .invalidConfig:
            return StatusBadge(text: String(localized: "Error"), color: TerminalColors.red)
        case .unverified:
            return StatusBadge(text: String(localized: "Not Verified"), color: TerminalColors.amber)
        }
    }

    private func checkHookPython() async {
        isCheckingPython = true
        hasHookPython = await Task.detached(priority: .utility) { DeveloperTools.hasPython() }.value
        isCheckingPython = false
    }

    private func approveCodexHooks() {
        guard let executable = codexSetup?.executableURL, !isApprovingCodex else { return }
        isApprovingCodex = true
        Task {
            // Utility, like the check: it blocks on Codex's replies, which arrive on a lower-priority thread.
            let readiness = await Task.detached(priority: .utility) {
                CodexHookStatusService.approve(executable: executable)
            }.value
            isApprovingCodex = false
            didApproveCodex = readiness == .approved
            codexApprovalFailed = readiness != .approved
            if didApproveCodex {
                codexSetup = CodexHookSetup(executableURL: executable, readiness: readiness)
            }
        }
    }

    private func checkCodexSetup() async {
        guard codexHooksStatus == .installed else {
            codexSetup = nil
            isCheckingCodex = false
            return
        }
        isCheckingCodex = true
        let applicationURLs = ["com.openai.codex", "com.openai.chat"].compactMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
        _ = await codexCheckTask?.value
        guard !Task.isCancelled else { return }
        let task = Task.detached(priority: .utility) {
            CodexHookStatusService.check(applicationURLs: applicationURLs)
        }
        codexCheckTask = task
        let result = await task.value
        if codexCheckTask == task { codexCheckTask = nil }
        guard !Task.isCancelled else { return }
        codexSetup = result
        isCheckingCodex = false
    }

    private func usageStatus() -> StatusBadge {
        let sessions = sessionStore.sortedSessions
        let state = PanelUsageBadgeState.resolve(
            isClaudeUsageConnected: usageConnected,
            hasActiveClaudeSession: sessions.contains { $0.provider == .claude },
            hasActiveCodexSession: sessions.contains { $0.provider == .codex },
            codexHooksInstalled: codexHooksStatus == .installed,
            hasActiveDevinSessionWithUsage: sessions.contains { $0.provider == .devin }
                && DevinUsageService.shared.hasUsageData
        )
        return StatusBadge(text: state.text, color: state.color)
    }

    private func hooksEnabled(for provider: AgentProvider) -> Bool {
        switch provider {
        case .claude:
            claudeHooksEnabled
        case .codex:
            codexHooksEnabled
        case .devin:
            devinHooksEnabled
        }
    }

    private func toggleHooks(for provider: AgentProvider) {
        let requestedEnabled = !hooksEnabled(for: provider)
        let status = IntegrationCoordinator.shared.setHooksEnabled(requestedEnabled, for: provider)
        // Enabling can fail (provider missing, install error), in which case the
        // preference is not persisted — read it back instead of assuming.
        let enabled = AppSettings.areHooksEnabled(for: provider)

        switch provider {
        case .claude:
            claudeHooksEnabled = enabled
            claudeHooksStatus = status
            ClaudeAccountStore.shared.refresh()
        case .codex:
            codexHooksEnabled = enabled
            codexHooksStatus = status
            codexSetup = nil
            codexApprovalFailed = false
            didApproveCodex = false
            codexCheckRevision += 1
        case .devin:
            devinHooksEnabled = enabled
            devinHooksStatus = status
        }
    }

    private func refreshHookStatuses() {
        ClaudeAccountStore.shared.refresh()
        claudeHooksStatus = IntegrationCoordinator.shared.installStatus(for: .claude)
        codexHooksStatus = IntegrationCoordinator.shared.installStatus(for: .codex)
        devinHooksStatus = IntegrationCoordinator.shared.installStatus(for: .devin)
        claudeHooksEnabled = AppSettings.areHooksEnabled(for: .claude)
        codexHooksEnabled = AppSettings.areHooksEnabled(for: .codex)
        devinHooksEnabled = AppSettings.areHooksEnabled(for: .devin)
        codexCheckRevision += 1
    }

    private func statusBadge(_ text: String, color: Color) -> some View {
        SettingsStatusBadge(text: text, color: color)
    }

    private func statusBadge(_ status: StatusBadge) -> some View {
        statusBadge(status.text, color: status.color)
    }

    private func refreshEmotionAnalysisStatus() {
        let provider = AppSettings.emotionAnalysisProvider
        if hasStoredApiKey(for: provider) {
            emotionAnalysisStatus = StatusBadge(text: provider.displayName, color: TerminalColors.green)
        } else if let error = EmotionAnalysisCredentials.shared.readError(for: provider) {
            emotionAnalysisStatus = savedKeyBadge(for: error)
        } else if provider == .claude,
                  EmotionAnalysisCredentials.shared.claudeSettingsConfig() != nil {
            emotionAnalysisStatus = StatusBadge(text: "Claude Code", color: TerminalColors.green)
        } else {
            emotionAnalysisStatus = StatusBadge(text: String(localized: "No Key"), color: TerminalColors.red)
        }
    }

    private func hasStoredApiKey(for provider: EmotionAnalysisProvider) -> Bool {
        AppSettings.apiKey(for: provider)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updateManager.state {
        case .checking:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text("Checking…")
                    .panelFont(size: 10)
                    .foregroundColor(TerminalColors.dimmedText)
            }
        case .upToDate:
            statusBadge(String(localized: "Up to date"), color: TerminalColors.green)
        case .updateAvailable:
            statusBadge(String(localized: "Update available"), color: TerminalColors.amber)
        case .downloading:
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                Text("Downloading...")
                    .panelFont(size: 10)
                    .foregroundColor(TerminalColors.dimmedText)
            }
        case .readyToInstall:
            statusBadge(String(localized: "Ready to install"), color: TerminalColors.green)
        case .error(let failure):
            statusBadge(failure.label, color: TerminalColors.red)
        case .idle:
            Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                .panelFont(size: 10)
                .foregroundColor(TerminalColors.dimmedText)
        }
    }
}

#Preview {
    PanelSettingsView()
        .frame(width: 402, height: 400)
        .background(Color.black)
}
