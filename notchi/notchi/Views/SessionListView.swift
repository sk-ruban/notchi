import SwiftUI

struct SessionListView: View {
    let entries: [SessionListEntry]
    let titleForSession: (SessionData) -> String
    let selectedSessionId: String?
    @Binding var hoveredSessionId: String?
    let onSelectSession: (String) -> Void
    let onSelectSubagent: (_ sessionId: String, _ subagentId: String) -> Void
    let onDeleteSession: (String) -> Void

    @State private var colorPickingSessionId: String?

    private static let paletteGap: CGFloat = 6
    /// Past the list on every side, so a click on the island or below the rows closes the palette too.
    private static let dismissReach: CGFloat = 1_000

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
                                isHovered: session.id == hoveredSessionId || session.id == colorPickingSessionId,
                                isPickingColor: session.id == colorPickingSessionId,
                                isDelegate: isDelegate,
                                onTap: { onSelectSession(session.id) },
                                onPickColor: { openPalette(for: session.id) },
                                onHover: { updateHover($0, sessionId: session.id) },
                                onDelete: { onDeleteSession(session.id) }
                            )

                            ForEach(session.activeSubagents) { subagent in
                                SubagentRowView(
                                    subagent: subagent,
                                    accentColor: SessionColorStore.shared.accentColor(for: session),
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
        .overlayPreferenceValue(SessionDotAnchorKey.self) { dots in
            GeometryReader { geometry in
                if let session = colorPickingSession, let dot = dots[session.id] {
                    palette(for: session, dot: geometry[dot])
                }
            }
        }
        .onChange(of: colorPickingSession?.id) { _, sessionId in
            // The session can end while its palette is open.
            if sessionId == nil { closePalette() }
        }
        .onDisappear {
            if colorPickingSessionId != nil { closePalette() }
        }
    }

    private func palette(for session: SessionData, dot: CGPoint) -> some View {
        ZStack(alignment: .topLeading) {
            // A click anywhere else closes the palette without opening the session under it.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: closePalette)
                .padding(-Self.dismissReach)

            SessionColorPalette(selected: SessionColorStore.shared.color(for: session)) { color in
                SessionColorStore.shared.setColor(color, for: session)
                closePalette()
            }
            // Hangs from the dot by its bottom edge, so its height never has to be measured.
            .frame(width: 0, height: 0, alignment: .bottomLeading)
            .offset(
                x: dot.x - SessionColorPalette.tailInset,
                y: dot.y - Self.paletteGap - SessionColorPalette.tailHeight
            )
        }
    }

    private var colorPickingSession: SessionData? {
        guard let colorPickingSessionId else { return nil }
        return entries.lazy.compactMap { entry -> SessionData? in
            guard case .session(let session, _) = entry else { return nil }
            return session.id == colorPickingSessionId ? session : nil
        }.first
    }

    private func openPalette(for sessionId: String) {
        colorPickingSessionId = sessionId
        // Keeps the session's sprite lit while its color changes.
        hoveredSessionId = sessionId
    }

    private func closePalette() {
        colorPickingSessionId = nil
        hoveredSessionId = nil
    }

    private func updateHover(_ hovering: Bool, sessionId: String) {
        guard colorPickingSessionId == nil else { return }
        if hovering {
            hoveredSessionId = sessionId
        } else if hoveredSessionId == sessionId {
            // SwiftUI may deliver a leave after another row's enter; only the owner clears.
            hoveredSessionId = nil
        }
    }
}
