import SwiftUI

/// Marks numbers that count what agents on another Mac used. Names that Mac when hovered, or says what it takes
/// to have its costs counted too.
struct OtherMacIcon: View {
    let name: String
    let spendRequirement: T3RemoteUsage.SpendRequirement?

    private static let size: CGFloat = 10
    private static let hoverSize: CGFloat = 16
    private nonisolated static let bubbleGap: CGFloat = 2
    /// Fits left of the icon beside a long account name.
    private static let bubbleMaxWidth: CGFloat = 200

    @State private var isHovered = false
    @Environment(\.panelScale) private var panelScale

    private var label: String {
        switch spendRequirement {
        case nil: String(localized: "Includes \(name)")
        case .pairAgain: String(localized: "Pair again to include costs on \(name)")
        case .showInUsage: String(localized: "Turn on “Show in Usage” in T3 Code to include costs on \(name)")
        }
    }

    private var color: Color {
        if spendRequirement != nil { return TerminalColors.amber }
        return isHovered ? TerminalColors.primaryText : TerminalColors.dimmedText
    }

    var body: some View {
        Image(systemName: "desktopcomputer")
            .panelIcon(size: Self.size)
            .foregroundColor(color)
            .frame(width: Self.hoverSize * panelScale, height: Self.hoverSize * panelScale)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.15)) { isHovered = hovering }
            }
            .overlay(alignment: .bottomTrailing) {
                if isHovered {
                    bubble
                        .frame(width: Self.bubbleMaxWidth * panelScale, alignment: .trailing)
                        .visualEffect { content, bubble in
                            content.offset(y: bubble.size.height + Self.bubbleGap)
                        }
                        .transition(.opacity)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(label)
    }

    private var bubble: some View {
        Text(label)
            .panelFont(size: 10)
            .foregroundStyle(TerminalColors.primaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .hoverBubble()
    }
}
