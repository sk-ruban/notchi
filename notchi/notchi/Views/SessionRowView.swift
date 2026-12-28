import SwiftUI

struct SessionRowView: View {
    let session: SessionData
    let title: String
    let isSelected: Bool
    let isHovered: Bool
    var isPickingColor = false
    /// A T3 Code delegate, listed under the chat that started it.
    var isDelegate = false
    let onTap: () -> Void
    let onPickColor: () -> Void
    let onHover: (Bool) -> Void
    let onDelete: () -> Void

    @State private var isTrashHovered = false
    @State private var isDotHovered = false

    private static let delegateIndent: CGFloat = 12
    private static let dotSize: CGFloat = 5
    private static let dotRingSize: CGFloat = 13
    /// Reaches from the row's edge to its title, because missing the dot would open the session instead.
    private static let dotTarget = CGSize(width: 21, height: 24)

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                if isDelegate {
                    Text(verbatim: "└")
                        .panelFont(size: 11)
                        .foregroundColor(TerminalColors.dimmedText)
                        .accessibilityHidden(true)
                }

                colorButton

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .panelFont(size: 12, weight: .medium)
                            .foregroundColor(TerminalColors.primaryText)
                            .lineLimit(1)
                            .layoutPriority(1)

                        if let account = badgeAccount {
                            ClaudeAccountBadge(account: account)
                        }
                    }

                    if let preview = session.activityPreview {
                        Text(preview)
                            .panelFont(size: 10)
                            .foregroundColor(TerminalColors.dimmedText)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if let contextTokens = session.contextTokens {
                    ContextUsageBar(usage: ContextUsage(usedTokens: contextTokens, windowTokens: session.contextWindowTokens))
                }

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .panelFont(size: 11)
                        .foregroundColor(TerminalColors.dimmedText.opacity(isTrashHovered ? 1 : 0.9))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Remove session"))
                .onHover { isTrashHovered = $0 }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, isDelegate ? Self.delegateIndent : 0)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .background(isSelected || isHovered ? TerminalColors.hoverBackground : Color.clear)
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }

    private var colorButton: some View {
        Button(action: onPickColor) {
            stateIndicator
                .frame(width: Self.dotSize, height: Self.dotSize)
                .overlay {
                    Circle()
                        .stroke(accentColor.opacity(isDotHovered || isPickingColor ? 0.8 : 0), lineWidth: 1)
                        .frame(width: Self.dotRingSize, height: Self.dotRingSize)
                }
                .frame(width: Self.dotTarget.width, height: Self.dotTarget.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Color"))
        .onHover { isDotHovered = $0 }
        .anchorPreference(key: SessionDotAnchorKey.self, value: .center) { [session.id: $0] }
        // Takes no more room in the row than the dot itself.
        .padding(.horizontal, (Self.dotSize - Self.dotTarget.width) / 2)
        .padding(.vertical, (Self.dotSize - Self.dotTarget.height) / 2)
    }

    @ViewBuilder
    private var stateIndicator: some View {
        if session.isProcessing {
            ProcessingSpinner(color: accentColor)
        } else {
            Circle()
                .fill(accentColor)
        }
    }

    private var accentColor: Color {
        SessionColorStore.shared.accentColor(for: session)
    }

    private var badgeAccount: ClaudeAccount? {
        let accounts = ClaudeAccountStore.shared
        guard session.provider == .claude, accounts.showsAccountBadges else { return nil }
        return accounts.account(forSessionDirectory: session.claudeConfigDirectory)
    }
}

private struct ClaudeAccountBadge: View {
    let account: ClaudeAccount

    @Environment(\.panelScale) private var panelScale

    private static let horizontalPadding: CGFloat = 5
    private static let verticalPadding: CGFloat = 1
    private static let backgroundOpacity = 0.18

    var body: some View {
        Text(account.name)
            .panelFont(size: 9, weight: .semibold)
            .foregroundColor(account.color.color)
            .lineLimit(1)
            .padding(.horizontal, Self.horizontalPadding * panelScale)
            .padding(.vertical, Self.verticalPadding * panelScale)
            .background(account.color.color.opacity(Self.backgroundOpacity), in: Capsule())
            .fixedSize()
    }
}
