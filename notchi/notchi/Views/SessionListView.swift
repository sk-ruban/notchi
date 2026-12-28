import SwiftUI

struct SessionListView: View {
    let entries: [SessionListEntry]
    let titleForSession: (SessionData) -> String
    let selectedSessionId: String?
    @Binding var hoveredSessionId: String?
    let onSelectSession: (String) -> Void
    let onSelectSubagent: (_ sessionId: String, _ subagentId: String) -> Void
    let onDeleteSession: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sessions")
                .panelFont(size: 11, weight: .medium)
                .foregroundColor(TerminalColors.secondaryText)
                .padding(.top, 8)
                .padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(entries) { entry in
                        switch entry {
                        case .session(let session, let isDelegate):
                            SessionRowView(
                                session: session,
                                title: titleForSession(session),
                                isSelected: session.id == selectedSessionId,
                                isHovered: session.id == hoveredSessionId,
                                isDelegate: isDelegate,
                                onTap: { onSelectSession(session.id) },
                                onHover: { updateHover($0, sessionId: session.id) },
                                onDelete: { onDeleteSession(session.id) }
                            )

                            ForEach(session.activeSubagents) { subagent in
                                SubagentRowView(
                                    subagent: subagent,
                                    accentColor: session.provider.accentColor,
                                    onTap: { onSelectSubagent(session.id, subagent.id) },
                                    onHover: { updateHover($0, sessionId: session.id) }
                                )
                            }

                        case .waitingParent(_, let name):
                            WaitingParentRowView(name: name)
                        }
                    }
                }
            }
            .frame(maxHeight: 200)
        }
    }

    private func updateHover(_ hovering: Bool, sessionId: String) {
        if hovering {
            hoveredSessionId = sessionId
        } else if hoveredSessionId == sessionId {
            // SwiftUI may deliver a leave after another row's enter; only the owner clears.
            hoveredSessionId = nil
        }
    }
}
