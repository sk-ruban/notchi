import SwiftUI

/// Island sprites grow as their session's context window fills, so the session closest to running out is the
/// biggest one on the grass. Only the size changes; the creature stays the same.
enum SpriteGrowth {
    /// How much bigger than its normal size a sprite is drawn once the context window is full.
    static let fullContextGrowth: CGFloat = 0.4
    static let animation = Animation.easeInOut(duration: 0.6)

    static func scale(contextTokens: Int?, contextWindowTokens: Int) -> CGFloat {
        guard let contextTokens else { return 1 }
        let fraction = ContextUsage(usedTokens: contextTokens, windowTokens: contextWindowTokens).fraction
        return 1 + fullContextGrowth * CGFloat(max(0, fraction))
    }

    static func scale(for session: SessionData) -> CGFloat {
        scale(contextTokens: session.contextTokens, contextWindowTokens: session.contextWindowTokens)
    }

    /// The gap the island leaves between a sprite and its name label, and the room that label needs.
    static let labelGap: CGFloat = 2
    static let labelHeight: CGFloat = 20

    /// How far a sprite's name label rises with it. A grown sprite at the back of the island would push the
    /// label past the island's top edge, where it is clipped, so the label stops there.
    static func labelLift(scale: CGFloat, spriteSize: CGFloat, spriteYOffset: CGFloat, islandHeight: CGFloat) -> CGFloat {
        let restingTop = spriteSize + labelGap - spriteYOffset + labelHeight
        return min(spriteSize * (scale - 1), max(0, islandHeight - restingTop))
    }
}

/// Grows a sprite from its feet, easing to the new size when its session's context changes.
struct SpriteGrowthEffect: ViewModifier {
    let scale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // Scoped to the scale, so the sprite sheet stepping to its next frame underneath never eases along.
        content.animation(reduceMotion ? nil : SpriteGrowth.animation) {
            $0.scaleEffect(scale, anchor: .bottom)
        }
    }
}

/// Raises a sprite's name label by as much as the sprite has grown.
struct SpriteGrowthLift: ViewModifier {
    let session: SessionData
    let islandHeight: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelScale) private var panelScale

    func body(content: Content) -> some View {
        let growth = SpriteGrowth.scale(for: session)
        let lift = SpriteGrowth.labelLift(
            scale: growth,
            spriteSize: SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale),
            spriteYOffset: session.spriteYOffset,
            islandHeight: islandHeight
        )
        content
            .offset(y: -lift)
            .animation(reduceMotion ? nil : SpriteGrowth.animation, value: growth)
            // Another sprite's label starts at that sprite's height instead of gliding over from this one.
            .id(session.id)
    }
}
