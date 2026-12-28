import SwiftUI

/// Subagents that started together, as one card in their parent's activity feed.
struct SubagentCardView: View {
    let subagents: [Subagent]
    let spriteFamily: NotchiSpriteFamily
    var hueRotation: Angle?
    let onOpen: (Subagent) -> Void

    @Environment(\.panelScale) private var panelScale

    private static let cornerRadius: CGFloat = 8
    private static let spriteScale: CGFloat = 0.75
    private static let spriteSize: CGFloat = 24

    var body: some View {
        VStack(spacing: 0) {
            ForEach(subagents) { subagent in
                Button { onOpen(subagent) } label: { row(for: subagent) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius)
                .strokeBorder(Color.white.opacity(0.12))
        }
        .padding(.vertical, 4)
    }

    private func row(for subagent: Subagent) -> some View {
        HStack(spacing: 8) {
            SessionSpriteView(
                state: NotchiState(task: subagent.displayedTask, spriteFamily: spriteFamily),
                isPrimarySprite: false,
                mirrorSeed: subagent.id
            )
            .modifier(SpriteHueRotation(angle: hueRotation))
            .scaleEffect(Self.spriteScale * panelScale)
            .frame(width: Self.spriteSize * panelScale, height: Self.spriteSize * panelScale)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: subagent.title)
                    .panelFont(size: 12, weight: .medium)
                    .foregroundColor(TerminalColors.primaryText)
                if let subtitle = subagent.subtitle {
                    Text(verbatim: subtitle)
                        .panelFont(size: 11)
                        .foregroundColor(TerminalColors.dimmedText)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)

            Spacer(minLength: 8)

            SubagentStatusLabel(subagent: subagent)

            Image(systemName: "chevron.right")
                .panelFont(size: 10, weight: .semibold)
                .foregroundColor(TerminalColors.secondaryText)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

/// "Running 23s", counting up until the subagent finishes.
struct SubagentStatusLabel: View {
    let subagent: Subagent

    var body: some View {
        Group {
            if let finishedAt = subagent.finishedAt {
                label(at: finishedAt)
            } else {
                TimelineView(.periodic(from: subagent.startedAt, by: 1)) { label(at: $0.date) }
            }
        }
        .fixedSize()
    }

    private func label(at date: Date) -> some View {
        HStack(spacing: 5) {
            Text(status)
                .foregroundColor(statusColor)
            if let elapsed = WorkingIndicatorPresentation.elapsedDisplay(since: subagent.startedAt, now: date) {
                Text(verbatim: elapsed)
                    .monospacedDigit()
                    .foregroundColor(TerminalColors.secondaryText)
            }
        }
        .panelFont(size: 11)
    }

    private var status: String {
        if subagent.finishedAt != nil { return String(localized: "Completed") }
        return subagent.task == .waiting ? String(localized: "Waiting") : String(localized: "Running", comment: "A subagent's status, followed by how long it has been running.")
    }

    private var statusColor: Color {
        if subagent.finishedAt != nil { return TerminalColors.green }
        return subagent.task == .waiting ? TerminalColors.amber : TerminalColors.secondaryText
    }
}
