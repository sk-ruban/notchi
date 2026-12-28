import SwiftUI

/// The chat that started the delegates listed under it, while T3 Code has it stopped waiting for them.
struct WaitingParentRowView: View {
    let name: String

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(TerminalColors.dimmedText)
                .frame(width: 5, height: 5)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .panelFont(size: 12, weight: .medium)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)

                Text("Waiting on subagents")
                    .panelFont(size: 10)
                    .foregroundColor(TerminalColors.dimmedText)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
