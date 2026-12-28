import SwiftUI

/// The colors a session can take, in a bubble whose tail points at the session's dot.
struct SessionColorPalette: View {
    let selected: SessionColor?
    var isBelowDot = false
    let onPick: (SessionColor?) -> Void

    @Environment(\.panelScale) private var panelScale

    /// From the bubble's leading edge to its tail, so the caller can line the tail up with the dot. The dot of
    /// an opened session is closer to the panel's edge, which would clip a bubble reaching further out.
    static func tailInset(isBelowDot: Bool) -> CGFloat { isBelowDot ? 11 : 18 }
    static let tailHeight: CGFloat = 5

    private static let swatchSize: CGFloat = 16
    private static let swatchSpacing: CGFloat = 9
    private static let selectedRingWidth: CGFloat = 2
    private static let selectedRingInset: CGFloat = -3
    private static let bubblePadding: CGFloat = 10
    private static let fill = Color(red: 0.17, green: 0.17, blue: 0.18)

    var body: some View {
        HStack(spacing: Self.swatchSpacing * panelScale) {
            swatch(nil)
            ForEach(SessionColor.allCases, id: \.self) { color in
                swatch(color)
            }
        }
        .padding(Self.bubblePadding * panelScale)
        .background(alignment: isBelowDot ? .topLeading : .bottomLeading) {
            Tail()
                .fill(Self.fill)
                .frame(width: Self.tailHeight * 2, height: Self.tailHeight)
                .scaleEffect(y: isBelowDot ? -1 : 1)
                .offset(
                    x: Self.tailInset(isBelowDot: isBelowDot) - Self.tailHeight,
                    y: isBelowDot ? -Self.tailHeight : Self.tailHeight
                )
        }
        .background(Self.fill, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
        .fixedSize()
    }

    private func swatch(_ color: SessionColor?) -> some View {
        Button(action: { onPick(color) }) {
            Group {
                if let color {
                    Circle().fill(color.color)
                } else {
                    Image(systemName: "circle.slash")
                        .resizable()
                        .foregroundColor(TerminalColors.secondaryText)
                }
            }
            .frame(width: Self.swatchSize * panelScale, height: Self.swatchSize * panelScale)
            .overlay {
                Circle()
                    .stroke(Color.white.opacity(color == selected ? 0.9 : 0), lineWidth: Self.selectedRingWidth)
                    .padding(Self.selectedRingInset)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color?.displayName ?? String(localized: "Default"))
        .accessibilityAddTraits(color == selected ? .isSelected : [])
    }

    private struct Tail: Shape {
        /// Into the bubble, so no gap shows where its corner curves away.
        private static let overlap: CGFloat = 3

        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.minY - Self.overlap))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY - Self.overlap))
                path.closeSubpath()
            }
        }
    }
}

extension View {
    /// Draws the session's colors over this view, pointing at its dot, until `onClose` clears the session.
    func sessionColorPalette(
        for session: SessionData?,
        isBelowDot: Bool = false,
        onClose: @escaping () -> Void
    ) -> some View {
        modifier(SessionColorPaletteOverlay(session: session, isBelowDot: isBelowDot, onClose: onClose))
    }
}

private struct SessionColorPaletteOverlay: ViewModifier {
    let session: SessionData?
    let isBelowDot: Bool
    let onClose: () -> Void

    private static let gap: CGFloat = 6
    /// Past the view on every side, so a click anywhere in the panel closes the palette.
    private static let dismissReach: CGFloat = 1_000

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(SessionDotAnchorKey.self) { dots in
                GeometryReader { geometry in
                    if let session, let dot = dots[session.id] {
                        palette(for: session, dot: geometry[dot])
                    }
                }
            }
            .onChange(of: session?.id) { previous, _ in
                // The session can end, or give way to another, while its palette is open.
                if previous != nil { onClose() }
            }
            .onDisappear {
                if session != nil { onClose() }
            }
    }

    private func palette(for session: SessionData, dot: CGPoint) -> some View {
        let distance = Self.gap + SessionColorPalette.tailHeight
        return ZStack(alignment: .topLeading) {
            // Catches the click, so it doesn't also press what's under it.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .padding(-Self.dismissReach)

            SessionColorPalette(selected: SessionColorStore.shared.color(for: session), isBelowDot: isBelowDot) { color in
                SessionColorStore.shared.setColor(color, for: session)
                onClose()
            }
            // Hangs from the dot by its near edge, so its height never has to be measured.
            .frame(width: 0, height: 0, alignment: isBelowDot ? .topLeading : .bottomLeading)
            .offset(
                x: dot.x - SessionColorPalette.tailInset(isBelowDot: isBelowDot),
                y: isBelowDot ? dot.y + distance : dot.y - distance
            )
        }
    }
}
