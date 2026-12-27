import SwiftUI

/// The small buttons under a provider that still needs setting up.
struct SetupButtonStyle: ButtonStyle {
    var isProminent = false
    @Environment(\.panelScale) private var panelScale
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .panelFont(size: 10, weight: .medium)
            .foregroundColor(isProminent ? .black : TerminalColors.primaryText)
            .lineLimit(1)
            .padding(.horizontal, 8 * panelScale)
            .padding(.vertical, 5 * panelScale)
            .background(
                fillColor(isHighlighted: isHovered || configuration.isPressed),
                in: RoundedRectangle(cornerRadius: 4 * panelScale)
            )
            .onHover { hovering in
                isHovered = hovering
            }
            .opacity(isEnabled ? 1 : 0.5)
    }

    private func fillColor(isHighlighted: Bool) -> Color {
        guard isProminent else { return isHighlighted ? TerminalColors.hoverBackground : TerminalColors.subtleBackground }
        return isHighlighted ? TerminalColors.green.opacity(0.8) : TerminalColors.green
    }
}
