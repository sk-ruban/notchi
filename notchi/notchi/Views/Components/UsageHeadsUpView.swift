import SwiftUI

/// The line that drops out of the closed notch when a limit is nearly used up.
struct UsageHeadsUpView: View {
    let limit: UsageLimit
    let width: CGFloat
    /// The sprite goes on the ring's side, right below it.
    let isSpriteOnRight: Bool
    let onOpen: () -> Void

    static let minimumWidth: CGFloat = 260
    static let height: CGFloat = 50
    /// Half the sprite's width: the notch's ring moves here to sit right above it.
    static let spriteCenterX: CGFloat = 16
    private static let minimumTextScale = 0.75

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                if !isSpriteOnRight { sprite }
                VStack(alignment: .leading, spacing: 2) {
                    Text(limit.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(TerminalColors.primaryText)
                    if let resetText = limit.resetText {
                        Text(resetText)
                            .font(.system(size: 11))
                            .foregroundColor(TerminalColors.secondaryText)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(Self.minimumTextScale)
                Spacer(minLength: 0)
                if isSpriteOnRight { sprite }
            }
            .frame(width: width, height: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sprite: some View {
        SessionSpriteView(
            state: NotchiState(task: .waiting, emotion: .sad, spriteFamily: limit.provider.spriteFamily),
            isPrimarySprite: true
        )
        .accessibilityHidden(true)
    }
}
