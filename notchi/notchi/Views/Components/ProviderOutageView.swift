import SwiftUI

struct ProviderOutageDot: View {
    let outage: ProviderOutage
    let provider: AgentProvider
    var diameter: CGFloat = 6

    var body: some View {
        Circle()
            .fill(outage.severity == .down ? TerminalColors.red : TerminalColors.amber)
            .frame(width: diameter, height: diameter)
            .accessibilityElement()
            .accessibilityLabel(outage.title(for: provider))
    }
}

/// Says a provider is in trouble; clicking it opens the provider's status page.
struct ProviderOutageRow: View {
    let outage: ProviderOutage
    let provider: AgentProvider

    @State private var isHovering = false

    var body: some View {
        Button {
            HapticService.shared.playNavigationTap()
            if let page = ProviderStatusPage(provider: provider) {
                NSWorkspace.shared.open(page.url)
            }
        } label: {
            HStack(spacing: 6) {
                ProviderOutageDot(outage: outage, provider: provider)
                    .accessibilityHidden(true)
                Text(outage.title(for: provider))
                    .panelFont(size: 11, weight: .medium)
                    .foregroundColor(TerminalColors.primaryText)
                if let since = outage.sinceText(now: Date()) {
                    Text(since)
                        .panelFont(size: 11)
                        .foregroundColor(TerminalColors.secondaryText)
                }
                Spacer(minLength: 8)
                HStack(spacing: 3) {
                    Text("Status page")
                    Image(systemName: "arrow.up.right")
                        .accessibilityHidden(true)
                }
                .panelFont(size: 10)
                .foregroundColor(isHovering ? TerminalColors.primaryText : TerminalColors.secondaryText)
            }
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
