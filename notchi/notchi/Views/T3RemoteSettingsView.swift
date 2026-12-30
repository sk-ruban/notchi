import SwiftUI

/// Pairs notchi with T3 Code on another Mac, opened from T3 Code's row in Providers.
struct T3RemoteSettingsView: View {
    private enum Progress: Equatable {
        case idle
        case pairing
        case failed(message: String)
    }

    var service: T3RemoteService = .shared

    @State private var address = ""
    @State private var code = ""
    @State private var progress: Progress = .idle

    private static let addressPlaceholder = "mac-mini:3773"
    private static let codePlaceholder = "XXXXXXXXXXXX"
    private static let fieldMinWidth: CGFloat = 180
    private static let fieldMaxWidth: CGFloat = 260

    private var needsPairing: Bool {
        service.status == .notPaired || service.status == .signInEnded
    }

    private var canPair: Bool {
        progress != .pairing && ![address, code].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Text("Shows the threads, usage and costs of T3 Code on another Mac. In T3 Code on this Mac, open Settings → Sharing & access, set “Showing access for” to the other Mac, then create a link. Enter its code below with the other Mac's name or IP address. Costs only include agents with “Show in Usage” turned on in Settings → Providers. Notchi can't change anything there.")
                .panelFont(size: 11)
                .foregroundColor(TerminalColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if needsPairing {
                SettingsRowView(icon: "desktopcomputer", title: "Address") {
                    field($address, placeholder: Self.addressPlaceholder)
                }
                SettingsRowView(icon: "key", title: "Pairing Code") {
                    field($code, placeholder: Self.codePlaceholder, isSecret: true)
                }
                actionRow(icon: "link", title: "Connect", action: pair) {
                    if progress == .pairing {
                        SettingsStatusBadge(text: String(localized: "Connecting"), color: TerminalColors.amber)
                    }
                }
                .disabled(!canPair)
            } else {
                SettingsRowView(icon: "desktopcomputer", title: LocalizedStringKey(service.machineName ?? "")) {
                    let badge = service.status.badge
                    SettingsStatusBadge(text: badge.text, color: badge.color)
                }
            }
            // Also offered once the sign-in has ended, for a user who doesn't want to pair again.
            if service.status != .notPaired {
                actionRow(icon: "xmark.circle", title: "Disconnect", action: unpair) { EmptyView() }
                    .disabled(progress == .pairing)
            }

            if case .failed(let message) = progress {
                Text(message)
                    .panelFont(size: 11)
                    .foregroundColor(TerminalColors.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: address) { _, text in useLink(in: text) }
        .onChange(of: code) { _, text in useLink(in: text) }
    }

    private func field(_ text: Binding<String>, placeholder: String, isSecret: Bool = false) -> some View {
        ZStack(alignment: .leading) {
            Group {
                if isSecret {
                    SecureField("", text: text)
                } else {
                    TextField("", text: text)
                }
            }
            .textFieldStyle(.plain)
            .panelFont(size: 11, design: .monospaced)
            .foregroundColor(TerminalColors.primaryText)
            .padding(.horizontal, SettingsLayout.fieldHorizontalPadding)
            .padding(.vertical, SettingsLayout.fieldVerticalPadding)
            .background(Color.white.opacity(0.06))
            .cornerRadius(6)
            .onSubmit(pair)

            if text.wrappedValue.isEmpty {
                Text(verbatim: placeholder)
                    .panelFont(size: 11, design: .monospaced)
                    .foregroundColor(TerminalColors.dimmedText)
                    .padding(.leading, SettingsLayout.fieldHorizontalPadding)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: Self.fieldMinWidth, maxWidth: Self.fieldMaxWidth)
    }

    private func actionRow(
        icon: String,
        title: LocalizedStringKey,
        action: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> some View
    ) -> some View {
        Button(action: action) {
            SettingsRowView(icon: icon, title: title, trailing: trailing)
        }
        .buttonStyle(.plain)
    }

    /// A link pasted into either field fills in both, and is complete, so it's used right away.
    private func useLink(in text: String) {
        guard progress != .pairing else { return }
        progress = .idle
        guard let link = T3PairingLink(text) else { return }
        address = link.address
        code = link.code
        pair()
    }

    private func pair() {
        guard canPair else { return }
        progress = .pairing
        Task {
            do {
                try await service.pair(address: address, code: code)
                address = ""
                code = ""
                progress = .idle
            } catch {
                progress = .failed(message: Self.message(for: error))
            }
        }
    }

    private func unpair() {
        do {
            try service.unpair()
            progress = .idle
        } catch {
            progress = .failed(message: String(localized: "Couldn't disconnect"))
        }
    }

    static func message(for error: Error) -> String {
        switch error as? T3RemoteError {
        case .codeRejected:
            String(localized: "The other Mac didn't accept that code. It may have expired, been used already or be for a different Mac. Create a new one and check that it names the right Mac.")
        case .unencryptedAddress:
            String(localized: "Use an https:// address for a Mac outside your network.")
        case .thisMac:
            String(localized: "That's this Mac, whose threads already show up.")
        case .unsupportedVersion:
            String(localized: "Notchi doesn't work with that Mac's version of T3 Code. Update both, then try again.")
        case .pairingNotSaved:
            String(localized: "Couldn't save the connection to your keychain.")
        default:
            String(localized: "Couldn't reach T3 Code at that address.")
        }
    }
}

extension T3RemoteService.Status {
    var badge: (text: String, color: Color) {
        switch self {
        case .notPaired: (PanelUsageBadgeState.setup.text, PanelUsageBadgeState.setup.color)
        case .connecting: (String(localized: "Connecting"), TerminalColors.amber)
        case .connected: (PanelUsageBadgeState.connected.text, PanelUsageBadgeState.connected.color)
        case .unreachable: (String(localized: "Offline"), TerminalColors.amber)
        case .signInEnded: (String(localized: "Pair Again"), TerminalColors.red)
        }
    }
}
