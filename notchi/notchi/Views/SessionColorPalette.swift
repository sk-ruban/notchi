import SwiftUI

/// Where each session's dot sits, so the palette can point at it from outside the scrolling list, which
/// would clip it.
struct SessionDotAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGPoint>] { [:] }

    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The colors a session can take, in a bubble whose tail points at the session's dot.
struct SessionColorPalette: View {
    let selected: SessionColor?
    let onPick: (SessionColor?) -> Void

    @Environment(\.panelScale) private var panelScale

    /// From the bubble's leading edge to its tail, so the caller can line the tail up with the dot.
    static let tailInset: CGFloat = 18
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
        .background(alignment: .bottomLeading) {
            Tail()
                .fill(Self.fill)
                .frame(width: Self.tailHeight * 2, height: Self.tailHeight)
                .offset(x: Self.tailInset - Self.tailHeight, y: Self.tailHeight)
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
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.closeSubpath()
            }
        }
    }
}
