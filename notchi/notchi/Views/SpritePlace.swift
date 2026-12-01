import SwiftUI

/// Where one of the island's sprites stands, how big it is drawn and how it strolls from there.
/// Whatever draws a sprite or has to follow it (its tap target, a label) reads it from here.
struct SpritePlace: Equatable {
    /// The sprite's fixed spot: its feet, sideways from the middle of the island's bottom edge and
    /// up from it (negative).
    let home: CGPoint
    let size: CGFloat
    let stroll: GrassSpriteStroll

    /// Where the sprite's feet are now.
    func position(at date: Date) -> CGPoint {
        let pose = stroll.pose(at: date)
        return CGPoint(x: home.x + pose.xOffset, y: home.y + pose.yOffset)
    }

    /// What a session coming or going can change, and so what is worth animating when it does.
    var arrangement: [CGFloat] { [home.x, home.y, size] }
}

extension SpriteLayout {
    /// Ten times a second is enough for what follows a strolling sprite without drawing it: its tap
    /// target trails it by about a point, and the draw order by less.
    static let followInterval = 1.0 / 10
    /// How sprites move over, and shrink or grow, when a session coming or going rearranges them.
    static let rearrangeAnimation = Animation.easeInOut(duration: 0.3)
    /// Resting sprites stand at least this far apart, as a share of their size: their bodies clear
    /// each other, and at most outstretched arms touch.
    static let separationShare: CGFloat = 0.75

    static func separation(spriteSize: CGFloat) -> CGFloat {
        spriteSize * separationShare
    }

    /// How much a crowded island shrinks its sprites, like a camera pulling back. Up to four stand
    /// at full size. From five, three quarters makes them as wide as the gap `SessionData` leaves
    /// between fixed spots, so seven stand side by side. Past that they shrink once more and no
    /// further, to stay readable. Eighths keep both the 64 and the 72 point sprite on whole points.
    static func crowdScale(count: Int) -> CGFloat {
        switch count {
        case ...4: 1
        case 5...7: 0.75
        default: 0.625
        }
    }

    /// A sprite's drawn size. Whatever scales a sprite belongs here as one more factor, so that
    /// the sprite, its tap target and the room it keeps from the others all follow.
    static func spriteSize(panelScale: CGFloat, crowdScale: CGFloat = 1) -> CGFloat {
        size * spriteScale(panelScale: panelScale) * crowdScale
    }

    /// The depths a sprite's feet may stand at, as offsets from the island's bottom edge: from as
    /// near that edge as `SessionData` places a sprite, up to where its whole frame still fits under
    /// the ceiling. The whole frame counts because a speech bubble is drawn in it too.
    /// - Parameter ceiling: how far below the island's top edge sprites must stay.
    static func depthBand(totalHeight: CGFloat, ceiling: CGFloat, spriteSize: CGFloat) -> ClosedRange<CGFloat> {
        let nearest = SessionData.spriteYOffsetBounds.upperBound
        return min(nearest, ceiling + spriteSize - totalHeight)...nearest
    }

    /// A fixed spot's depth on this island: `SessionData` places it in a band of its own, which is
    /// squeezed or stretched over the island's.
    static func yOffset(yOffset: CGFloat, band: ClosedRange<CGFloat>) -> CGFloat {
        let placed = SessionData.spriteYOffsetBounds
        let share = (placed.upperBound - yOffset) / (placed.upperBound - placed.lowerBound)
        return band.upperBound - share * (band.upperBound - band.lowerBound)
    }

    /// The grass the island's sprites may stand on.
    static func grass(islandSize: CGSize, ceiling: CGFloat, spriteSize: CGFloat) -> GrassSpriteStroll.Area {
        let positions = SessionData.spriteXPositionBounds
        return GrassSpriteStroll.Area(
            x: xOffset(xPosition: positions.lowerBound, totalWidth: islandSize.width)
                ... xOffset(xPosition: positions.upperBound, totalWidth: islandSize.width),
            y: depthBand(totalHeight: islandSize.height, ceiling: ceiling, spriteSize: spriteSize)
        )
    }

    /// Moves fixed spots, sorted left to right, apart sideways just far enough that no two stand
    /// closer than `separation` both sideways and in depth. Two that are that far apart in depth are
    /// left alone: one stands behind the other, and they can walk past each other.
    static func spread(_ spots: [CGPoint], separation: CGFloat, within span: ClosedRange<CGFloat>) -> [CGPoint] {
        guard spots.count > 1 else { return spots }
        let last = spots.count - 1
        // Sprites that can't all fit share the span evenly.
        let spacing = min(separation, (span.upperBound - span.lowerBound) / CGFloat(last))
        func crowd(_ first: Int, _ second: Int) -> Bool {
            abs(spots[first].y - spots[second].y) < separation
        }

        // Pushing only rightwards and pushing only leftwards both make the room; halfway between
        // the two, neighbours step aside from each other instead of one giving all the way.
        var pushedRight = spots.map(\.x)
        var pushedLeft = pushedRight
        for index in 1...last {
            for earlier in 0..<index where crowd(earlier, index) {
                pushedRight[index] = max(pushedRight[index], pushedRight[earlier] + spacing)
            }
            let mirrored = last - index
            for later in (mirrored + 1)...last where crowd(mirrored, later) {
                pushedLeft[mirrored] = min(pushedLeft[mirrored], pushedLeft[later] - spacing)
            }
        }
        var xs = zip(pushedRight, pushedLeft).map { ($0 + $1) / 2 }

        // Whatever that left hanging over an end of the span comes back in, and moves its neighbours along.
        for index in xs.indices.reversed() {
            xs[index] = min(xs[index], span.upperBound)
            for later in xs.indices where later > index && crowd(index, later) {
                xs[index] = min(xs[index], xs[later] - spacing)
            }
        }
        for index in xs.indices {
            xs[index] = max(xs[index], span.lowerBound)
            for earlier in 0..<index where crowd(earlier, index) {
                xs[index] = max(xs[index], xs[earlier] + spacing)
            }
        }
        return zip(xs, spots).map { CGPoint(x: $0, y: $1.y) }
    }

    /// Every session's place on an island of this size, by session id.
    /// - Parameter ceiling: how far below the island's top edge sprites must stay; 0 lets them
    ///   stand right up to it.
    static func places(
        for sessions: [SessionData],
        islandSize: CGSize,
        ceiling: CGFloat = 0,
        panelScale: CGFloat,
        reduceMotion: Bool
    ) -> [String: SpritePlace] {
        let size = spriteSize(panelScale: panelScale, crowdScale: crowdScale(count: sessions.count))
        let separation = Self.separation(spriteSize: size)
        let grass = Self.grass(islandSize: islandSize, ceiling: ceiling, spriteSize: size)
        // Sorted, so the same sessions always spread the same way.
        let sessions = sessions.sorted { ($0.spriteXPosition, $0.id) < ($1.spriteXPosition, $1.id) }
        let homes = spread(
            sessions.map {
                CGPoint(
                    x: xOffset(xPosition: $0.spriteXPosition, totalWidth: islandSize.width),
                    y: yOffset(yOffset: $0.spriteYOffset, band: grass.y)
                )
            },
            separation: separation,
            within: grass.x
        )

        var places: [String: SpritePlace] = [:]
        for (index, session) in sessions.enumerated() {
            var neighbours = homes
            neighbours.remove(at: index)
            places[session.id] = SpritePlace(
                home: homes[index],
                size: size,
                stroll: GrassSpriteStroll(
                    seed: session.id,
                    clock: session.strollClock,
                    room: GrassSpriteStroll.room(
                        home: homes[index],
                        neighbours: neighbours,
                        grass: grass,
                        separation: separation
                    ),
                    reduceMotion: reduceMotion
                )
            )
        }
        return places
    }
}
