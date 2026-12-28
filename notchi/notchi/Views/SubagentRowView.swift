import SwiftUI

/// A running subagent, listed under its parent session's row.
struct SubagentRowView: View {
    let subagent: Subagent
    let accentColor: Color
    let onTap: () -> Void
    let onHover: (Bool) -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Text(verbatim: "└")
                    .panelFont(size: 11)
                    .foregroundColor(TerminalColors.dimmedText)
                    .accessibilityHidden(true)

                stateIndicator
                    .frame(width: 12)

                Text(verbatim: subagent.label)
                    .panelFont(size: 11)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 23)
            .padding(.trailing, 8)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }

    @ViewBuilder
    private var stateIndicator: some View {
        if subagent.task == .waiting {
            Circle()
                .fill(TerminalColors.amber)
                .frame(width: 5, height: 5)
        } else {
            ProcessingSpinner(color: accentColor)
        }
    }
}
