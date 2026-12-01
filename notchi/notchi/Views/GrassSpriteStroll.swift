import CoreGraphics
import Foundation

/// A sprite's stroll along the grass. Its time is cut into slots, and in each it does one small thing:
/// shuffles a few steps, wanders over to another patch, looks around, or just rests. The pose is a
/// pure function of the session's seed and stroll clock, so the island, the tap target under the
/// sprite and any other view of the same island agree on it without a shared timer.
struct GrassSpriteStroll: Equatable {
    struct Pose: Equatable {
        /// Points from the sprite's fixed spot: sideways, and in depth, where negative is up the grass
        /// and so farther from the viewer.
        var xOffset: CGFloat = 0
        var yOffset: CGFloat = 0
        /// How high the current step lifts the sprite.
        var hop: CGFloat = 0
        /// Set while the sprite walks or looks around, and for a little after a walk; nil leaves the
        /// facing to the mirror policy.
        var facesLeft: Bool?
    }

    /// A stretch of grass: a span sideways and a span in depth.
    struct Area: Equatable {
        var x: ClosedRange<CGFloat>
        var y: ClosedRange<CGFloat>

        fileprivate func nearest(to point: CGPoint) -> CGPoint {
            CGPoint(
                x: min(max(point.x, x.lowerBound), x.upperBound),
                y: min(max(point.y, y.lowerBound), y.upperBound)
            )
        }
    }

    /// How far from its fixed spot a sprite strays at most. Less in depth than sideways, so walks
    /// slant a little without turning into climbs.
    static let reach = CGSize(width: 20, height: 8)
    /// Seconds on the stroll clock per slot, fixed per sprite. A slot holds one outing of a few seconds
    /// at most, so a sprite rests far longer than it moves; moving much more than that soon gets annoying.
    static let slotDurations: ClosedRange<UInt64> = 25...37
    /// An outing keeps this far from both ends of its slot, so two never come closer than twice this.
    static let slotMargin: TimeInterval = 6
    /// A sprite keeps to one patch of its room for this many slots: it wanders there in the first and
    /// potters about in the rest.
    static let slotsPerPatch = 3
    /// How the slots spent pottering divide up; the sprite rests in what is left.
    static let shuffleShare = 0.6
    static let lookAroundShare = 0.2
    /// Points a shuffle covers sideways, and how far it drifts in depth for each of them. Most
    /// shuffles are near the short end.
    static let shuffleLengths: ClosedRange<CGFloat> = 3...15
    static let shuffleSlants: ClosedRange<CGFloat> = -0.5...0.5
    /// Points per second once a walk is under way, picked per walk.
    static let walkSpeeds: ClosedRange<CGFloat> = 8...14
    /// Seconds a stretch of a walk spends getting going and coming to rest, on top of its distance.
    static let settleTime: TimeInterval = 0.4
    /// Bends a stretch's ease, picked per stretch: below 1 the sprite sets off briskly and settles
    /// slowly, above 1 the other way round.
    static let easePowers: ClosedRange<Double> = 0.8...1.3
    /// How many walks stop for a moment on the way, where along the way, and for how long. Shorter
    /// walks don't.
    static let hesitationShare = 0.3
    static let hesitationPoints: ClosedRange<CGFloat> = 0.35...0.65
    static let hesitations: ClosedRange<TimeInterval> = 0.3...0.8
    static let shortestHesitantWalk: CGFloat = 8
    /// How many walks go a little too far, turn and come back, by how much, and how long the turn takes.
    static let turnBackShare = 0.15
    static let overshoots: ClosedRange<CGFloat> = 3...8
    static let turnPauses: ClosedRange<TimeInterval> = 0.25...0.5
    /// Seconds a sprite looking around faces each way.
    static let lookDurations: ClosedRange<TimeInterval> = 0.5...1
    /// How long, at most, a sprite keeps facing the way it walked once it has arrived, so the timed
    /// mirroring can't turn it round the moment it stops. Kept to about one beat of a working sprite's
    /// mirroring (10-15 seconds), which goes on as usual the rest of the time.
    static let headingHold: TimeInterval = 10
    /// There is no walk sprite sheet, so small hops stand in for steps, and one marks each turn of a
    /// look around.
    static let hopHeight: CGFloat = 1.5
    static let hopLength: CGFloat = 5
    static let turnHopTime: TimeInterval = 0.3

    private let seed: UInt64
    private let clock: StrollClock
    private let room: Area
    private let slotDuration: TimeInterval
    private let reduceMotion: Bool

    /// - Parameter room: the offsets from its fixed spot the sprite may stand at; see `room(home:neighbours:grass:separation:)`.
    init(seed: String, clock: StrollClock, room: Area, reduceMotion: Bool) {
        let seed = SpriteMirrorPolicy.hash("\(seed)|stroll")
        self.seed = seed
        self.clock = clock
        self.room = room
        let spread = Self.slotDurations.upperBound - Self.slotDurations.lowerBound + 1
        self.slotDuration = TimeInterval(Self.slotDurations.lowerBound + seed % spread)
        self.reduceMotion = reduceMotion
    }

    /// The offsets from its fixed spot a sprite may stroll to: on the grass, and never less than
    /// `separation` from where a neighbour may stand. Two sprites are kept apart along the direction
    /// they are farther apart in, each to its own half of the spare room, and are free in the other;
    /// that is what lets one walk past in front of or behind another without ever resting on it.
    static func room(home: CGPoint, neighbours: [CGPoint], grass: Area, separation: CGFloat) -> Area {
        var left = min(reach.width, home.x - grass.x.lowerBound)
        var right = min(reach.width, grass.x.upperBound - home.x)
        var up = min(reach.height, home.y - grass.y.lowerBound)
        var down = min(reach.height, grass.y.upperBound - home.y)

        // Neighbours spread to exactly the separation can come out a hair short of it.
        let closest = separation - 0.001
        for neighbour in neighbours {
            let sideways = neighbour.x - home.x
            let depth = neighbour.y - home.y
            if max(abs(sideways), abs(depth)) < closest {
                // Too close already on their fixed spots: neither takes a step towards the other.
                if sideways <= 0 { left = 0 }
                if sideways >= 0 { right = 0 }
                if depth <= 0 { up = 0 }
                if depth >= 0 { down = 0 }
            } else if abs(sideways) >= abs(depth) {
                let share = (abs(sideways) - separation) / 2
                if sideways < 0 { left = min(left, share) } else { right = min(right, share) }
            } else {
                let share = (abs(depth) - separation) / 2
                if depth < 0 { up = min(up, share) } else { down = min(down, share) }
            }
        }

        return Area(x: -max(0, left)...max(0, right), y: -max(0, up)...max(0, down))
    }

    /// Whether the sprite may move, which is when the views drawing it need a running timeline.
    var isActive: Bool {
        clock.isRunning && strolls
    }

    private var strolls: Bool {
        let longerSide = max(room.x.upperBound - room.x.lowerBound, room.y.upperBound - room.y.lowerBound)
        return !reduceMotion && longerSide >= Self.shuffleLengths.lowerBound
    }

    func pose(at date: Date) -> Pose {
        guard strolls else { return Pose() }

        let time = clock.time(at: date)
        let slot = Int(time / slotDuration)
        let sinceSlotStart = time - TimeInterval(slot) * slotDuration
        let from = spot(after: slot - 1)
        let to = destination(of: slot, from: from)

        if to != from {
            return walking(in: slot, from: from, to: to, at: sinceSlotStart)
        }
        if plan(for: slot) == .lookAround {
            return lookingAround(in: slot, from: from, at: sinceSlotStart)
        }
        return Self.standing(at: from)
    }

    private static func standing(at spot: CGPoint) -> Pose {
        Pose(xOffset: spot.x, yOffset: spot.y)
    }

    // MARK: - Where it goes

    private enum Plan {
        case rest, lookAround, shuffle, wander
    }

    private func plan(for slot: Int) -> Plan {
        guard slot % Self.slotsPerPatch != 0 else { return .wander }
        let chance = unit(slot, .plan)
        if chance < Self.shuffleShare { return .shuffle }
        return chance < Self.shuffleShare + Self.lookAroundShare ? .lookAround : .rest
    }

    /// Where the sprite stands once the slot's outing is over.
    private func spot(after slot: Int) -> CGPoint {
        // Before its first slot the sprite stands on its fixed spot.
        guard slot >= 0 else { return .zero }
        // A wander ends on a spot picked for its slot alone, so looking back stops at the patch's first slot.
        let wander = slot - slot % Self.slotsPerPatch
        return (wander...slot).reduce(.zero) { spot, slot in destination(of: slot, from: spot) }
    }

    /// Where the slot's walk ends, or `from` when the slot has none.
    private func destination(of slot: Int, from: CGPoint) -> CGPoint {
        switch plan(for: slot) {
        case .wander:
            // Picked without looking at the room and then held to it, so a room that shrinks moves
            // only the sprites it leaves outside.
            return room.nearest(to: CGPoint(
                x: Self.reach.width * CGFloat(2 * unit(slot, .target) - 1),
                y: Self.reach.height * CGFloat(2 * unit(slot, .depth) - 1)
            ))
        case .shuffle:
            let lengths = Self.shuffleLengths
            let chance = CGFloat(unit(slot, .target))
            // Squaring the chance is what keeps most shuffles short.
            let length = lengths.lowerBound + (lengths.upperBound - lengths.lowerBound) * chance * chance
            return CGPoint(
                x: Self.stepped(from.x, by: roll(slot, .side) & 1 == 0 ? -length : length, within: room.x),
                y: Self.stepped(from.y, by: length * pick(Self.shuffleSlants, slot, .depth), within: room.y)
            )
        case .lookAround, .rest:
            return from
        }
    }

    /// At the edge of its room the sprite turns the other way.
    private static func stepped(_ from: CGFloat, by step: CGFloat, within span: ClosedRange<CGFloat>) -> CGFloat {
        let to = span.contains(from + step) ? from + step : from - step
        return min(max(to, span.lowerBound), span.upperBound)
    }

    // MARK: - How it gets there

    /// One stretch of a walk, from one standstill to the next. Times are seconds into the slot.
    private struct Stretch {
        let from: CGPoint
        let to: CGPoint
        var start: TimeInterval = 0
        let duration: TimeInterval
        let easePower: Double

        var end: TimeInterval { start + duration }
        var length: CGFloat { hypot(to.x - from.x, to.y - from.y) }

        /// The point `progress` of the way along, never past either end.
        func point(at progress: CGFloat) -> CGPoint {
            guard progress < 1 else { return to }
            func between(_ from: CGFloat, _ to: CGFloat) -> CGFloat {
                min(max(from + (to - from) * progress, min(from, to)), max(from, to))
            }
            return CGPoint(x: between(from.x, to.x), y: between(from.y, to.y))
        }
    }

    /// A walk is one stretch, or two with a short stop between them: a hesitation on the way, or a
    /// turn after going a little too far.
    private func walk(in slot: Int, from: CGPoint, to: CGPoint) -> (first: Stretch, second: Stretch?) {
        let speed = pick(Self.walkSpeeds, slot, .speed)
        let shape = unit(slot, .shape)
        let length = hypot(to.x - from.x, to.y - from.y)
        var via = to
        var stop: TimeInterval = 0

        if shape < Self.hesitationShare, length >= Self.shortestHesitantWalk {
            let point = pick(Self.hesitationPoints, slot, .stopPoint)
            via = CGPoint(x: from.x + (to.x - from.x) * point, y: from.y + (to.y - from.y) * point)
            stop = pick(Self.hesitations, slot, .stop)
        } else if shape >= 1 - Self.turnBackShare {
            // Carrying straight on, as far as its room lets it.
            let sideways = (to.x - from.x) / length
            let depth = (to.y - from.y) / length
            let overshoot = min(
                pick(Self.overshoots, slot, .stopPoint),
                Self.space(past: to.x, heading: sideways, in: room.x),
                Self.space(past: to.y, heading: depth, in: room.y)
            )
            if overshoot >= Self.overshoots.lowerBound {
                via = room.nearest(to: CGPoint(x: to.x + sideways * overshoot, y: to.y + depth * overshoot))
                stop = pick(Self.turnPauses, slot, .stop)
            }
        }

        func stretch(from: CGPoint, to: CGPoint, ease: Choice) -> Stretch {
            Stretch(
                from: from,
                to: to,
                duration: Self.settleTime + TimeInterval(hypot(to.x - from.x, to.y - from.y) / speed),
                easePower: pick(Self.easePowers, slot, ease)
            )
        }
        var first = stretch(from: from, to: via, ease: .firstEase)
        var second = via == to ? nil : stretch(from: via, to: to, ease: .secondEase)
        let duration = first.duration + (second.map { stop + $0.duration } ?? 0)
        first.start = Self.slotMargin + (slotDuration - 2 * Self.slotMargin - duration) * unit(slot, .start)
        second?.start = first.end + stop
        return (first, second)
    }

    /// How far a sprite heading `heading` points along this span for each point it walks can go past
    /// `position` before it leaves the span.
    private static func space(past position: CGFloat, heading: CGFloat, in span: ClosedRange<CGFloat>) -> CGFloat {
        if heading > 0 { return (span.upperBound - position) / heading }
        if heading < 0 { return (span.lowerBound - position) / heading }
        return .greatestFiniteMagnitude
    }

    private func walking(in slot: Int, from: CGPoint, to: CGPoint, at sinceSlotStart: TimeInterval) -> Pose {
        let walk = walk(in: slot, from: from, to: to)
        guard sinceSlotStart > walk.first.start else { return Self.standing(at: from) }

        // Halfway through the stop between two stretches the sprite turns to the second.
        var stretch = walk.first
        if let second = walk.second, sinceSlotStart >= (walk.first.end + second.start) / 2 {
            stretch = second
        }
        let progress = min(1, max(0, (sinceSlotStart - stretch.start) / stretch.duration))
        let bent = pow(progress, stretch.easePower)
        let eased = CGFloat(bent * bent * (3 - 2 * bent))
        // Exactly on the spot once there, so nothing shifts when the next slot takes over.
        var pose = Self.standing(at: stretch.point(at: progress < 1 ? eased : 1))
        // A sprite stopped mid-walk (it is waiting for you, say) just stands where it is, and its new
        // state picks the facing.
        guard clock.isRunning else { return pose }
        // Whole hops, so the sprite lands exactly as it comes to a stop.
        let hops = max(1, (stretch.length / Self.hopLength).rounded())
        pose.hop = Self.hopHeight * abs(sin(.pi * hops * eased))
        // Straight up or down the grass there is no side to face, so the sprite keeps the one it had.
        if stretch.to.x != stretch.from.x, sinceSlotStart < (walk.second ?? walk.first).end + Self.headingHold {
            pose.facesLeft = stretch.to.x < stretch.from.x
        }
        return pose
    }

    /// The sprite faces one way and then the other, with a small hop for each turn, and stays where it is.
    private func lookingAround(in slot: Int, from: CGPoint, at sinceSlotStart: TimeInterval) -> Pose {
        var pose = Self.standing(at: from)
        guard clock.isRunning else { return pose }

        let first = pick(Self.lookDurations, slot, .firstLook)
        let second = pick(Self.lookDurations, slot, .secondLook)
        let start = Self.slotMargin + (slotDuration - 2 * Self.slotMargin - first - second) * unit(slot, .start)
        let sinceStart = sinceSlotStart - start
        guard sinceStart >= 0, sinceStart < first + second else { return pose }

        let isSecondLook = sinceStart >= first
        pose.facesLeft = (roll(slot, .side) & 1 == 0) != isSecondLook
        let sinceTurn = isSecondLook ? sinceStart - first : sinceStart
        if sinceTurn < Self.turnHopTime {
            pose.hop = Self.hopHeight * CGFloat(sin(.pi * sinceTurn / Self.turnHopTime))
        }
        return pose
    }

    // MARK: - Seeded choices

    private enum Choice: UInt64 {
        case plan, target, depth, side, start, speed, shape, stopPoint, stop, firstEase, secondEase, firstLook, secondLook
    }

    /// One of a slot's seeded choices (SplitMix64), cheap enough to recompute every frame.
    private func roll(_ slot: Int, _ choice: Choice) -> UInt64 {
        var z = seed &+ (UInt64(bitPattern: Int64(slot)) &* 16 &+ choice.rawValue &+ 1) &* 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A choice as a number from 0 up to, but not including, 1.
    private func unit(_ slot: Int, _ choice: Choice) -> Double {
        Double(roll(slot, choice) >> 11) / Double(1 << 53)
    }

    private func pick<Value: BinaryFloatingPoint>(_ range: ClosedRange<Value>, _ slot: Int, _ choice: Choice) -> Value {
        range.lowerBound + (range.upperBound - range.lowerBound) * Value(unit(slot, choice))
    }
}
