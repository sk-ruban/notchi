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

    /// How far a grown sprite moves its name label. A sprite grows up and out from its feet: a name above it
    /// rises with it, a name beside it is pushed outward, and a name under its feet stays where it is.
    static func labelShift(
        side: SpriteNameLabelPosition.Side,
        scale: CGFloat,
        spriteSize: CGFloat,
        spriteYOffset: CGFloat,
        islandHeight: CGFloat
    ) -> CGSize {
        let outward = spriteSize * (scale - 1) / 2
        switch side {
        case .above:
            let lift = labelLift(
                scale: scale,
                spriteSize: spriteSize,
                spriteYOffset: spriteYOffset,
                islandHeight: islandHeight
            )
            return CGSize(width: 0, height: -lift)
        case .below:
            return .zero
        case .left:
            return CGSize(width: -outward, height: 0)
        case .right:
            return CGSize(width: outward, height: 0)
        }
    }
}

/// The room a sprite has on its island. In the notch the top of the island lies behind the notch and the
/// header buttons, so a sprite stands and grows under a ceiling; a floating island has none.
struct SpriteRoom {
    let placement: IslandPlacement
    let islandHeight: CGFloat
    /// How far down from the island's top edge the notch and the header buttons reach.
    let ceiling: CGFloat
    /// A sprite's size before it grows.
    let spriteSize: CGFloat

    /// Where a sprite's feet rest, from the island's bottom edge (negative is up). A sprite placed at the
    /// back would have its head above the ceiling, so it stands as far back as fits under it. The whole
    /// frame counts as the sprite: its speech bubble is part of the art, drawn up to the first row.
    func yOffset(_ spriteYOffset: CGFloat) -> CGFloat {
        guard placement == .notch else { return spriteYOffset }
        let furthestBack = ceiling + spriteSize - islandHeight
        // Never past the bottom edge, where the session list starts.
        return min(0, max(spriteYOffset, furthestBack))
    }

    /// How big a sprite is drawn: as big as its context makes it while its head stays under the ceiling,
    /// and never smaller than its own size.
    func scale(contextScale: CGFloat, spriteYOffset: CGFloat) -> CGFloat {
        guard placement == .notch, spriteSize > 0 else { return contextScale }
        let room = islandHeight + yOffset(spriteYOffset) - ceiling
        return min(contextScale, max(1, room / spriteSize))
    }

    func yOffset(for session: SessionData) -> CGFloat {
        yOffset(session.spriteYOffset)
    }

    func scale(for session: SessionData) -> CGFloat {
        scale(contextScale: SpriteGrowth.scale(for: session), spriteYOffset: session.spriteYOffset)
    }
}

private struct IslandCeilingKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// How far down from its top edge an island in the notch is covered by the notch and the header buttons.
    var islandCeiling: CGFloat {
        get { self[IslandCeilingKey.self] }
        set { self[IslandCeilingKey.self] = newValue }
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

/// Moves a sprite's name label out of the way of the sprite as it grows.
struct SpriteGrowthLift: ViewModifier {
    let session: SessionData
    let side: SpriteNameLabelPosition.Side
    let room: SpriteRoom

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let growth = room.scale(for: session)
        let shift = SpriteGrowth.labelShift(
            side: side,
            scale: growth,
            spriteSize: room.spriteSize,
            spriteYOffset: room.yOffset(for: session),
            islandHeight: room.islandHeight
        )
        content
            .offset(shift)
            .animation(reduceMotion ? nil : SpriteGrowth.animation, value: growth)
            // Another sprite's label starts at that sprite's height instead of gliding over from this one.
            .id(session.id)
    }
}
