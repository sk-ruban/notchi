import SwiftUI

struct DeveloperToolsSetupView: View {
    let isChecking: Bool
    let install: () -> Void
    let recheck: () -> Void
    @State private var didRequestInstall = false
    @Environment(\.panelScale) private var panelScale

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * panelScale) {
            Text("Notchi needs Apple’s free developer tools to follow your sessions. Without them, none will show up.")
                .panelFont(size: 10)
                .foregroundColor(TerminalColors.amber)
                .fixedSize(horizontal: false, vertical: true)

            if didRequestInstall {
                Text("Finish Apple’s installer, then check again.")
                    .panelFont(size: 10)
                    .foregroundColor(TerminalColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6 * panelScale) {
                Button("Install") {
                    didRequestInstall = true
                    install()
                }
                .buttonStyle(SetupButtonStyle(isProminent: !didRequestInstall))

                Button(isChecking ? "Checking…" : "Check Again", action: recheck)
                    .buttonStyle(SetupButtonStyle(isProminent: didRequestInstall))
                    .disabled(isChecking)
            }
        }
        .padding(.horizontal, SettingsLayout.pickerOptionHorizontalPadding)
        .padding(.top, 4 * panelScale)
        .padding(.bottom, 8 * panelScale)
    }
}
