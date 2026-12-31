import SwiftUI

/// Connects notchi to Devin's API, opened from Devin Cloud's row in Providers.
struct DevinCloudSettingsView: View {
    private enum ConnectState: Equatable {
        case idle
        case connecting
        case tokenRejected
        case failed
        case disconnectFailed
    }

    var service: DevinCloudService = .shared

    @State private var tokenInput = ""
    @State private var connectState: ConnectState = .idle
    @State private var autoConnectTask: Task<Void, Never>?
    @FocusState private var isTokenFocused: Bool

    private static let tokenPlaceholder = "cog_..."
    private static let tokenFieldMinWidth: CGFloat = 180
    private static let tokenFieldMaxWidth: CGFloat = 260

    private var isConnected: Bool {
        service.connection == .connected
    }

    // Like a rejection, it stops applying once the user starts typing a replacement.
    private var savedTokenProblem: String? {
        guard case .tokenUnreadable(let error) = service.connection, connectState == .idle, tokenInput.isEmpty else { return nil }
        return error.keyMessage
    }

    private var hasTokenInput: Bool {
        !tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Text("Shows your sessions running on Devin's servers. Paste a personal access token from Devin's settings.")
                .panelFont(size: 11)
                .foregroundColor(TerminalColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            SettingsRowView(icon: "key", title: "API Key") {
                if isConnected {
                    HStack(spacing: 6) {
                        if connectState == .disconnectFailed {
                            SettingsStatusBadge(text: String(localized: "Couldn't disconnect"), color: TerminalColors.red)
                        }
                        SettingsStatusBadge(text: String(localized: "Connected"), color: TerminalColors.green)
                    }
                } else {
                    HStack(spacing: 6) {
                        failureBadge
                        tokenField
                    }
                }
            }

            if let savedTokenProblem {
                SettingsProblemText(text: savedTokenProblem)
            }

            if isConnected {
                actionRow(icon: "xmark.circle", title: "Disconnect", action: disconnect)
            } else {
                actionRow(icon: "arrow.up.right", title: "Get API Key") {
                    NSWorkspace.shared.open(DevinCloudService.tokenSettingsURL)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: tokenInput) { _, _ in
            if connectState != .connecting {
                connectState = .idle
            }
            scheduleAutoConnect()
        }
        .onDisappear {
            autoConnectTask?.cancel()
        }
    }

    @ViewBuilder
    private var failureBadge: some View {
        // The saved token's rejection stops applying once the user starts typing a replacement.
        if connectState == .tokenRejected || (connectState == .idle && service.connection == .tokenRejected && tokenInput.isEmpty) {
            SettingsStatusBadge(text: String(localized: "Token rejected"), color: TerminalColors.red)
        } else if connectState == .failed {
            SettingsStatusBadge(text: String(localized: "Couldn't connect"), color: TerminalColors.red)
        }
    }

    private var tokenField: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                SecureField("", text: $tokenInput)
                    .textFieldStyle(.plain)
                    .panelFont(size: 11, design: .monospaced)
                    .foregroundColor(TerminalColors.primaryText)
                    .padding(.horizontal, SettingsLayout.fieldHorizontalPadding)
                    .padding(.vertical, SettingsLayout.fieldVerticalPadding)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(6)
                    .focused($isTokenFocused)
                    .onSubmit {
                        autoConnectTask?.cancel()
                        isTokenFocused = false
                        connect()
                    }

                if tokenInput.isEmpty {
                    Text(verbatim: Self.tokenPlaceholder)
                        .panelFont(size: 11, design: .monospaced)
                        .foregroundColor(TerminalColors.dimmedText)
                        .padding(.leading, SettingsLayout.fieldHorizontalPadding)
                        .allowsHitTesting(false)
                }
            }
            .frame(minWidth: Self.tokenFieldMinWidth, maxWidth: Self.tokenFieldMaxWidth)

            Button(action: clearToken) {
                Image(systemName: "xmark.circle.fill")
                    .panelFont(size: 14)
                    .foregroundColor(TerminalColors.dimmedText)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Clear API key"))
            .accessibilityLabel(String(localized: "Clear API key"))
            // Hidden rather than removed so the field doesn't jump when it empties.
            .opacity(tokenInput.isEmpty ? 0 : 1)
            .disabled(tokenInput.isEmpty)
        }
    }

    private func actionRow(icon: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsRowView(icon: icon, title: title) { EmptyView() }
        }
        .buttonStyle(.plain)
    }

    private func clearToken() {
        tokenInput = ""
        isTokenFocused = true
    }

    /// Each edit restarts the wait, so only the token the field settles on is tried.
    private func scheduleAutoConnect() {
        autoConnectTask?.cancel()
        guard hasTokenInput else {
            autoConnectTask = nil
            return
        }
        autoConnectTask = Task { @MainActor in
            try? await Task.sleep(for: SettingsLayout.apiKeyCheckDelay)
            guard !Task.isCancelled else { return }
            connect()
        }
    }

    /// Doesn't blur the token field, so an automatic connect doesn't take the cursor away mid-edit.
    /// Safe to run unasked: the service only saves a token Devin accepted.
    private func connect() {
        guard hasTokenInput, connectState != .connecting else { return }
        connectState = .connecting
        let token = tokenInput
        Task {
            do {
                try await service.connect(token: token, isStillWanted: { tokenInput == token })
                tokenInput = ""
                connectState = .idle
            } catch {
                // The field changed while this token was being tried: drop its result and try the new one.
                guard tokenInput == token else {
                    connectState = .idle
                    scheduleAutoConnect()
                    return
                }
                connectState = (error as? DevinCloudAPIError) == .tokenRejected ? .tokenRejected : .failed
            }
        }
    }

    private func disconnect() {
        do {
            try service.disconnect()
            connectState = .idle
        } catch {
            connectState = .disconnectFailed
        }
    }
}
