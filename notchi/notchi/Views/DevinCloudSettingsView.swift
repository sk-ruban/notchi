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
    @FocusState private var isTokenFocused: Bool

    private static let tokenPlaceholder = "cog_..."
    private static let tokenFieldMinWidth: CGFloat = 180
    private static let tokenFieldMaxWidth: CGFloat = 260

    private var isConnected: Bool {
        service.connection == .connected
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

            if isConnected {
                actionRow(icon: "xmark.circle", title: "Disconnect", action: disconnect)
            } else {
                actionRow(icon: "arrow.up.right", title: "Get API Key") {
                    NSWorkspace.shared.open(DevinCloudService.tokenSettingsURL)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var failureBadge: some View {
        if connectState == .tokenRejected || (connectState == .idle && service.connection == .tokenRejected) {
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
                    .onSubmit(connect)

                if tokenInput.isEmpty {
                    Text(verbatim: Self.tokenPlaceholder)
                        .panelFont(size: 11, design: .monospaced)
                        .foregroundColor(TerminalColors.dimmedText)
                        .padding(.leading, SettingsLayout.fieldHorizontalPadding)
                        .allowsHitTesting(false)
                }
            }
            .frame(minWidth: Self.tokenFieldMinWidth, maxWidth: Self.tokenFieldMaxWidth)

            Button(action: connect) {
                Image(systemName: "arrow.right.circle")
                    .panelFont(size: 14)
                    .foregroundColor(hasTokenInput ? TerminalColors.primaryText : TerminalColors.dimmedText)
            }
            .buttonStyle(.plain)
            .disabled(!hasTokenInput || connectState == .connecting)
            .accessibilityLabel(String(localized: "Save API key"))
        }
    }

    private func actionRow(icon: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsRowView(icon: icon, title: title) { EmptyView() }
        }
        .buttonStyle(.plain)
    }

    private func connect() {
        guard hasTokenInput, connectState != .connecting else { return }
        isTokenFocused = false
        connectState = .connecting
        let token = tokenInput
        Task {
            do {
                try await service.connect(token: token)
                tokenInput = ""
                connectState = .idle
            } catch DevinCloudAPIError.tokenRejected {
                connectState = .tokenRejected
            } catch {
                connectState = .failed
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
