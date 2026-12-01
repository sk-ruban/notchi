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
}

extension SpriteLayout {
    /// Ten times a second is enough for what follows a strolling sprite without drawing it: its tap
    /// target trails it by about a point, and the draw order by less.
    static let followInterval = 1.0 / 10
    /// How sprites move over when a session coming or going changes where they stand.
    static let rearrangeAnimation = Animation.easeInOut(duration: 0.3)
    /// Resting sprites stand at least this far apart, as a share of their size: their bodies clear
    /// each other, and at most outstretched arms touch.
    static let separationShare: CGFloat = 0.75

    static func separation(spriteSize: CGFloat) -> CGFloat {
        spriteSize * separationShare
    }

    /// The depths a sprite's feet may stand at, as offsets from the island's bottom edge. It is the
    /// band `SessionData` places sprites in, which is what fits under the notch; an island taller
    /// than the notch's lets them climb until their heads are a sprite's height from its top edge.
    static func depthBand(totalHeight: CGFloat, spriteSize: CGFloat) -> ClosedRange<CGFloat> {
        let placed = SessionData.spriteYOffsetBounds
        return min(placed.lowerBound, 2 * spriteSize - totalHeight)...placed.upperBound
    }

    /// A fixed spot's depth on this island: `SessionData` places it in its own band, and a taller
    /// island stretches that band over its own.
    static func yOffset(yOffset: CGFloat, band: ClosedRange<CGFloat>) -> CGFloat {
        let placed = SessionData.spriteYOffsetBounds
        guard band != placed else { return yOffset }
        let share = (placed.upperBound - yOffset) / (placed.upperBound - placed.lowerBound)
        return band.upperBound - share * (band.upperBound - band.lowerBound)
    }

    /// The grass the island's sprites may stand on.
    static func grass(islandSize: CGSize, spriteSize: CGFloat) -> GrassSpriteStroll.Area {
        let positions = SessionData.spriteXPositionBounds
        return GrassSpriteStroll.Area(
            x: xOffset(xPosition: positions.lowerBound, totalWidth: islandSize.width)
                ... xOffset(xPosition: positions.upperBound, totalWidth: islandSize.width),
            y: depthBand(totalHeight: islandSize.height, spriteSize: spriteSize)
        )
    }

    /// Moves positions, sorted left to right, apart just far enough that neighbours stand `spacing`
    /// apart within `span`. Sprites that can't all fit share the span evenly.
    static func spread(_ sorted: [CGFloat], spacing: CGFloat, within span: ClosedRange<CGFloat>) -> [CGFloat] {
        guard sorted.count > 1 else { return sorted }
        let last = sorted.count - 1
        let spacing = min(spacing, (span.upperBound - span.lowerBound) / CGFloat(last))

        // Pushing only rightwards and pushing only leftwards both make the room; halfway between
        // the two, neighbours step aside from each other instead of one giving all the way.
        var pushedRight = sorted
        var pushedLeft = sorted
        for index in 1...last {
            pushedRight[index] = max(pushedRight[index], pushedRight[index - 1] + spacing)
            pushedLeft[last - index] = min(pushedLeft[last - index], pushedLeft[last - index + 1] - spacing)
        }
        var spread = zip(pushedRight, pushedLeft).map { ($0 + $1) / 2 }

        // Whatever that left hanging over an end of the span comes back in, and moves its neighbours along.
        spread[last] = min(spread[last], span.upperBound)
        for index in 1...last {
            spread[last - index] = min(spread[last - index], spread[last - index + 1] - spacing)
        }
        spread[0] = max(spread[0], span.lowerBound)
        for index in 1...last {
            spread[index] = max(spread[index], spread[index - 1] + spacing)
        }
        return spread
    }

    /// Every session's place on an island of this size, by session id.
    static func places(
        for sessions: [SessionData],
        islandSize: CGSize,
        panelScale: CGFloat,
        reduceMotion: Bool
    ) -> [String: SpritePlace] {
        let size = Self.size * spriteScale(panelScale: panelScale)
        let separation = Self.separation(spriteSize: size)
        let grass = Self.grass(islandSize: islandSize, spriteSize: size)
        // Sorted, so the same sessions always spread the same way.
        let sessions = sessions.sorted { ($0.spriteXPosition, $0.id) < ($1.spriteXPosition, $1.id) }
        let homes = zip(
            spread(
                sessions.map { xOffset(xPosition: $0.spriteXPosition, totalWidth: islandSize.width) },
                spacing: separation,
                within: grass.x
            ),
            sessions.map { yOffset(yOffset: $0.spriteYOffset, band: grass.y) }
        ).map { CGPoint(x: $0, y: $1) }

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
