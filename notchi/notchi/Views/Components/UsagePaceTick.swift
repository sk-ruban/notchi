import SwiftUI

/// Marks on a usage bar where even use would be by now, which is the share of the time that has passed, and
/// says so when hovered. Lay it over the bar's track.
struct UsagePaceTick: View {
    let evenPercent: Double

    private static let width: CGFloat = 2
    private static let outlineWidth: CGFloat = 1.5
    private static let overhang: CGFloat = 2
    /// The line is too thin to hit, so hovering near it counts.
    private static let hoverSize = CGSize(width: 16, height: 18)
    private nonisolated static let bubbleGap: CGFloat = 6

    @State private var isHovered = false

    static func label(evenPercent: Double) -> String {
        let percent = "\(Int(evenPercent.rounded()))%"
        return String(localized: "\(percent) of the time has passed")
    }

    /// Centers the bubble on the line without letting it leave the bar's ends.
    nonisolated static func bubbleX(lineX: CGFloat, bubbleWidth: CGFloat, barWidth: CGFloat) -> CGFloat {
        max(0, min(lineX - bubbleWidth / 2, barWidth - bubbleWidth))
    }

    var body: some View {
        GeometryReader { geometry in
            let lineX = geometry.size.width * evenPercent / 100
            Capsule()
                .fill(TerminalColors.primaryText)
                .frame(width: Self.width, height: geometry.size.height + Self.overhang * 2)
                .padding(.horizontal, Self.outlineWidth)
                .background(Color.black)
                .frame(width: Self.hoverSize.width, height: Self.hoverSize.height)
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(.easeInOut(duration: 0.15)) { isHovered = hovering }
                }
                .position(x: lineX, y: geometry.size.height / 2)
                .overlay(alignment: .topLeading) {
                    if isHovered {
                        let barWidth = geometry.size.width
                        bubble
                            .visualEffect { content, bubble in
                                content.offset(
                                    x: Self.bubbleX(lineX: lineX, bubbleWidth: bubble.size.width, barWidth: barWidth),
                                    y: -bubble.size.height - Self.bubbleGap)
                            }
                            .transition(.opacity)
                    }
                }
        }
        .accessibilityHidden(true)
    }

    private var bubble: some View {
        Text(Self.label(evenPercent: evenPercent))
            .panelFont(size: 10)
            .foregroundStyle(TerminalColors.primaryText)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .hoverBubble()
    }
}
