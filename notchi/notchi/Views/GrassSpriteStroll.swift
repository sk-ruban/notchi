import Foundation

/// A sprite's stroll along the grass: now and then it walks a few steps to a nearby spot and rests
/// there. The pose is a pure function of the session's seed and stroll clock, so the island, the tap
/// target under the sprite and any other view of the same island agree on it without a shared timer.
struct GrassSpriteStroll: Equatable {
    struct Pose: Equatable {
        /// Points from the sprite's fixed spot.
        var xOffset: CGFloat = 0
        /// How high the current step lifts the sprite.
        var hop: CGFloat = 0
        /// Set from a walk's first step until a little after it ends; nil leaves the facing to the mirror policy.
        var facesLeft: Bool?
    }

    /// Resting spots sit one step apart, up to `maxSteps` either side of the fixed spot.
    static let stepLength: CGFloat = 10
    static let maxSteps = 2
    /// Points per second, averaged over a walk.
    static let walkSpeed: CGFloat = 12
    /// Seconds on the stroll clock per slot, fixed per sprite. A slot holds at most one walk of a few
    /// seconds, so a sprite rests far longer than it walks; moving much more than that soon gets annoying.
    static let slotDurations: ClosedRange<UInt64> = 40...70
    /// A walk starts in this part of its slot, which keeps two walks from running back to back.
    static let walkStartFractions: ClosedRange<Double> = 0.2...0.8
    /// How long, at most, a sprite keeps facing the way it walked once it has arrived, so the timed
    /// mirroring can't turn it round the moment it stops. Kept to about one beat of a working sprite's
    /// mirroring (10-15 seconds), which goes on as usual the rest of the time.
    static let headingHold: TimeInterval = 10
    /// There is no walk sprite sheet, so small hops stand in for steps.
    static let hopHeight: CGFloat = 1.5
    static let hopLength: CGFloat = 5
    /// Strolling never brings two sprites closer than half a sprite.
    static let minimumGap: CGFloat = SpriteLayout.size / 2

    static var reach: CGFloat { stepLength * CGFloat(maxSteps) }

    private let seed: UInt64
    private let clock: StrollClock
    private let steps: ClosedRange<Int>
    private let slotDuration: TimeInterval
    private let reduceMotion: Bool

    /// - Parameter room: the offsets from its fixed spot the sprite may stand at; see `room(home:neighbours:bounds:)`.
    init(seed: String, clock: StrollClock, room: ClosedRange<CGFloat>, reduceMotion: Bool) {
        let seed = SpriteMirrorPolicy.hash("\(seed)|stroll")
        self.seed = seed
        self.clock = clock
        self.steps = min(0, Int((room.lowerBound / Self.stepLength).rounded(.up)))...max(0, Int((room.upperBound / Self.stepLength).rounded(.down)))
        let spread = Self.slotDurations.upperBound - Self.slotDurations.lowerBound + 1
        self.slotDuration = TimeInterval(Self.slotDurations.lowerBound + seed % spread)
        self.reduceMotion = reduceMotion
    }

    /// The offsets from its fixed spot a sprite may stroll to: on the grass, and on its own side of the
    /// gap to each neighbour, so two sprites strolling towards each other still end up `minimumGap` apart.
    static func room(home: CGFloat, neighbours: [CGFloat], bounds: ClosedRange<CGFloat>) -> ClosedRange<CGFloat> {
        var left = min(reach, home - bounds.lowerBound)
        var right = min(reach, bounds.upperBound - home)
        for neighbour in neighbours {
            let share = (abs(neighbour - home) - minimumGap) / 2
            if neighbour <= home { left = min(left, share) }
            if neighbour >= home { right = min(right, share) }
        }
        return -max(0, left)...max(0, right)
    }

    /// Whether the sprite may move, which is when the views drawing it need a running timeline.
    var isActive: Bool {
        clock.isRunning && !reduceMotion && steps.lowerBound < steps.upperBound
    }

    func pose(at date: Date) -> Pose {
        guard !reduceMotion else { return Pose() }

        let time = clock.time(at: date)
        let slot = Int(time / slotDuration)
        let from = spot(slot - 1)
        let to = spot(slot)
        guard from != to else { return Pose(xOffset: from) }

        let distance = abs(to - from)
        let duration = TimeInterval(distance / Self.walkSpeed)
        let start = min(slotDuration * walkStartFraction(slot), slotDuration - duration)
        let sinceSetOff = time - TimeInterval(slot) * slotDuration - start
        guard sinceSetOff > 0 else { return Pose(xOffset: from) }

        let progress = min(1, sinceSetOff / duration)
        let eased = CGFloat(progress * progress * (3 - 2 * progress))
        var pose = Pose(xOffset: from + (to - from) * eased)
        // A sprite stopped mid-walk (it is waiting for you, say) just stands where it is, and its new
        // state picks the facing.
        guard clock.isRunning else { return pose }
        // Whole hops, so the sprite lands exactly as it arrives.
        let hops = (distance / Self.hopLength).rounded()
        pose.hop = Self.hopHeight * abs(sin(.pi * hops * eased))
        if sinceSetOff < duration + Self.headingHold {
            pose.facesLeft = to < from
        }
        return pose
    }

    /// Where the sprite rests once the slot's walk is done.
    private func spot(_ slot: Int) -> CGFloat {
        // Before its first slot the sprite stands on its fixed spot.
        guard slot >= 0 else { return 0 }
        let step = Int(roll(slot, 0) % UInt64(2 * Self.maxSteps + 1)) - Self.maxSteps
        return CGFloat(min(max(step, steps.lowerBound), steps.upperBound)) * Self.stepLength
    }

    private func walkStartFraction(_ slot: Int) -> Double {
        let unit = Double(roll(slot, 1) >> 11) / Double(1 << 53)
        let fractions = Self.walkStartFractions
        return fractions.lowerBound + (fractions.upperBound - fractions.lowerBound) * unit
    }

    /// One of a slot's seeded choices (SplitMix64), cheap enough to recompute every frame.
    private func roll(_ slot: Int, _ choice: UInt64) -> UInt64 {
        var z = seed &+ (UInt64(bitPattern: Int64(slot)) &* 2 &+ choice &+ 1) &* 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
