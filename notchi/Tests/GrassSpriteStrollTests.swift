import XCTest
@testable import notchi

@MainActor
final class GrassSpriteStrollTests: XCTestCase {
    private typealias Pose = GrassSpriteStroll.Pose

    private static let clockStart = Date(timeIntervalSinceReferenceDate: 1_000)
    private static let fullRoom = -GrassSpriteStroll.reach...GrassSpriteStroll.reach
    private static let seeds = ["session-a", "session-b", "claude:3f2c", "codex:17", "devin:9"]
    private static let sampleInterval: TimeInterval = 0.1
    private static let sampledTime: TimeInterval = 4 * 3600
    private static let islandWidth: CGFloat = 450

    // MARK: - Which sprites stroll

    func testOnlyIdleAndWorkingTasksStroll() {
        XCTAssertEqual(NotchiTask.allCases.filter(\.strolls), [.idle, .working])
    }

    func testSessionRunsItsStrollClockWhileIdleOrWorking() {
        let session = SessionData(sessionId: "strolls", cwd: "/tmp")
        XCTAssertTrue(session.strollClock.isRunning)

        session.updateTask(.working)
        XCTAssertTrue(session.strollClock.isRunning)

        session.updateTask(.idle)
        XCTAssertTrue(session.strollClock.isRunning)
    }

    func testSessionStopsItsStrollClockWhileWaitingCompactingOrSleeping() {
        let session = SessionData(sessionId: "stands-still", cwd: "/tmp")

        for strolling in [NotchiTask.idle, .working] {
            for still in [NotchiTask.waiting, .compacting, .sleeping] {
                session.updateTask(strolling)
                XCTAssertTrue(session.strollClock.isRunning, "\(strolling.rawValue) before \(still.rawValue)")

                session.updateTask(still)
                XCTAssertFalse(session.strollClock.isRunning, "\(strolling.rawValue) to \(still.rawValue)")
            }
        }
    }

    func testGoingFromIdleToWorkingAndBackLeavesTheStrollClockAlone() {
        let session = SessionData(sessionId: "keeps-strolling", cwd: "/tmp", sessionStartTime: Self.clockStart)
        let clock = session.strollClock

        session.updateTask(.working)
        XCTAssertEqual(session.strollClock, clock)

        session.updateTask(.idle)
        XCTAssertEqual(session.strollClock, clock)
    }

    func testWorkingSpriteThatStartsWaitingStopsWhereItStands() {
        let session = SessionData(sessionId: "needs-you", cwd: "/tmp", sessionStartTime: Self.clockStart)
        session.updateTask(.working)
        let working = islandStroll(for: session)

        session.updateTask(.waiting)
        // The task change is the session's latest activity, so this is the moment its clock stopped.
        let stoppedAt = session.lastActivity
        let waiting = islandStroll(for: session)
        let whereItStood = Pose(xOffset: working.pose(at: stoppedAt).xOffset)

        XCTAssertTrue(working.isActive)
        XCTAssertFalse(waiting.isActive)
        for seconds in stride(from: 0.0, through: 3600, by: 7) {
            XCTAssertEqual(waiting.pose(at: stoppedAt.addingTimeInterval(seconds)), whereItStood)
        }
    }

    func testIslandStrollsIdleAndWorkingSpritesAndKeepsTheOthersStill() {
        for task in NotchiTask.allCases {
            let session = SessionData(sessionId: "island-\(task.rawValue)", cwd: "/tmp", sessionStartTime: Self.clockStart)
            session.updateTask(task)

            let stroll = islandStroll(for: session)
            let offsets = Set(samples(of: stroll).map(\.pose.xOffset))

            XCTAssertEqual(stroll.isActive, task.strolls, task.rawValue)
            XCTAssertEqual(offsets.count > 1, task.strolls, task.rawValue)
        }
    }

    func testStrollClockCountsOnlyTheTimeItRan() {
        var clock = StrollClock(runningSince: Self.clockStart)

        clock.setRunning(false, at: Self.clockStart.addingTimeInterval(30))
        XCTAssertEqual(clock.time(at: Self.clockStart.addingTimeInterval(500)), 30)

        clock.setRunning(true, at: Self.clockStart.addingTimeInterval(600))
        XCTAssertEqual(clock.time(at: Self.clockStart.addingTimeInterval(610)), 40)
    }

    func testSpriteWhoseClockStopsStaysWhereItStopped() throws {
        let walking = runningStroll(seed: "session-a")
        let midWalk = try XCTUnwrap(sampleMidWalk(of: walking))
        var clock = StrollClock(runningSince: Self.clockStart)
        clock.setRunning(false, at: midWalk.date)

        let stopped = GrassSpriteStroll(seed: "session-a", clock: clock, room: Self.fullRoom, reduceMotion: false)

        XCTAssertFalse(stopped.isActive)
        XCTAssertEqual(stopped.pose(at: midWalk.date), Pose(xOffset: midWalk.pose.xOffset))
        for seconds in stride(from: 0.0, through: 3600, by: 7) {
            XCTAssertEqual(stopped.pose(at: midWalk.date.addingTimeInterval(seconds)), Pose(xOffset: midWalk.pose.xOffset))
        }
    }

    func testSpriteCarriesOnFromWhereItStoppedOnceItsClockRunsAgain() throws {
        let walking = runningStroll(seed: "session-a")
        let midWalk = try XCTUnwrap(sampleMidWalk(of: walking))
        let resumedAt = midWalk.date.addingTimeInterval(900)
        var clock = StrollClock(runningSince: Self.clockStart)
        clock.setRunning(false, at: midWalk.date)
        clock.setRunning(true, at: resumedAt)

        let resumed = GrassSpriteStroll(seed: "session-a", clock: clock, room: Self.fullRoom, reduceMotion: false)

        XCTAssertTrue(resumed.isActive)
        XCTAssertEqual(resumed.pose(at: resumedAt), midWalk.pose)
        for seconds in stride(from: 0.0, through: 600, by: 0.5) {
            XCTAssertEqual(
                resumed.pose(at: resumedAt.addingTimeInterval(seconds)).xOffset,
                walking.pose(at: midWalk.date.addingTimeInterval(seconds)).xOffset,
                accuracy: 0.001
            )
        }
    }

    // MARK: - Reduce motion

    func testReduceMotionKeepsTheSpriteOnItsSpot() {
        for seed in Self.seeds {
            let stroll = runningStroll(seed: seed, reduceMotion: true)

            XCTAssertFalse(stroll.isActive, seed)
            XCTAssertTrue(samples(of: stroll).allSatisfy { $0.pose == Pose() }, seed)
        }
    }

    // MARK: - Bounds

    func testSpriteStaysInsideItsRoom() {
        let rooms: [ClosedRange<CGFloat>] = [Self.fullRoom, -20...0, 0...20, -7...13, -2...2]
        for room in rooms {
            for seed in Self.seeds {
                let offsets = samples(of: runningStroll(seed: seed, room: room)).map(\.pose.xOffset)

                XCTAssertTrue(offsets.allSatisfy(room.contains), "\(seed) left \(room)")
                XCTAssertGreaterThan(Set(offsets).count, 1, "\(seed) never moved in \(room)")
            }
        }
    }

    func testSpriteWithNoRoomNeverMoves() {
        let stroll = runningStroll(seed: "session-a", room: -1...1)

        XCTAssertFalse(stroll.isActive)
        XCTAssertTrue(samples(of: stroll).allSatisfy { $0.pose == Pose() })
    }

    func testRoomReachesAFewStepsEitherSideOnOpenGrass() {
        XCTAssertEqual(GrassSpriteStroll.room(home: 0, neighbours: [], bounds: -180...180), Self.fullRoom)
        XCTAssertEqual(GrassSpriteStroll.room(home: 0, neighbours: [-200, 150], bounds: -180...180), Self.fullRoom)
    }

    func testRoomEndsAtTheEdgeOfTheGrass() {
        XCTAssertEqual(GrassSpriteStroll.room(home: 180, neighbours: [], bounds: -180...180), -20...0)
        XCTAssertEqual(GrassSpriteStroll.room(home: -174, neighbours: [], bounds: -180...180), -6...20)
    }

    func testRoomLeavesHalfTheSpareGapToANeighbour() {
        let gap = GrassSpriteStroll.minimumGap + 20

        let left = GrassSpriteStroll.room(home: 0, neighbours: [gap], bounds: -180...180)
        let right = GrassSpriteStroll.room(home: gap, neighbours: [0], bounds: -180...180)

        XCTAssertEqual(left, -20...10)
        XCTAssertEqual(right, -10...20)
        XCTAssertEqual((gap + right.lowerBound) - left.upperBound, GrassSpriteStroll.minimumGap)
    }

    func testRoomIsClosedTowardsANeighbourThatIsAlreadyTooClose() {
        let room = GrassSpriteStroll.room(home: 0, neighbours: [GrassSpriteStroll.minimumGap - 5], bounds: -180...180)

        XCTAssertEqual(room, -20...0)
    }

    func testIslandKeepsAStrollingSpriteOnTheGrass() {
        let totalWidth = Self.islandWidth
        let session = SessionData(sessionId: "on-the-grass", cwd: "/tmp", sessionStartTime: Self.clockStart)
        let home = SpriteLayout.xOffset(xPosition: session.spriteXPosition, totalWidth: totalWidth)
        // A hair of slack for a sprite standing exactly on the edge.
        let leftEdge = SpriteLayout.xOffset(xPosition: 0.05, totalWidth: totalWidth) - 0.001
        let rightEdge = SpriteLayout.xOffset(xPosition: 0.95, totalWidth: totalWidth) + 0.001
        let grass = leftEdge...rightEdge

        let stroll = islandStroll(for: session)
        let still = islandStroll(for: session, reduceMotion: true)

        XCTAssertTrue(stroll.isActive)
        XCTAssertTrue(samples(of: stroll).allSatisfy { grass.contains(home + $0.pose.xOffset) })
        XCTAssertFalse(still.isActive)
    }

    // MARK: - Determinism

    func testPoseDependsOnlyOnTheSessionAndItsStrollClock() {
        let first = samples(of: runningStroll(seed: "session-a")).map(\.pose)
        let second = samples(of: runningStroll(seed: "session-a")).map(\.pose)
        let other = samples(of: runningStroll(seed: "session-b")).map(\.pose)

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, other)
    }

    func testSpriteStartsOutOnItsSpot() {
        for seed in Self.seeds {
            XCTAssertEqual(runningStroll(seed: seed).pose(at: Self.clockStart), Pose(), seed)
        }
    }

    // MARK: - Pauses dominate

    func testWalkingIsAboutFourPercentOfTheTimeASpriteMayStroll() {
        // Sprites with shorter slots move a little more often than those with longer ones.
        let shares = Self.seeds.map { seed in
            outings(in: samples(of: runningStroll(seed: seed))).reduce(0) { $0 + $1.moving } / Self.sampledTime
        }

        for (seed, share) in zip(Self.seeds, shares) {
            XCTAssertGreaterThan(share, 0.025, seed)
            XCTAssertLessThan(share, 0.055, seed)
        }
        XCTAssertEqual(shares.reduce(0, +) / Double(shares.count), 0.04, accuracy: 0.007)
    }

    func testOutingsAreShortAndPausesBetweenThemLong() {
        // Sampling can stretch an outing by one sample at each end.
        let slack = 2 * Self.sampleInterval
        for seed in Self.seeds {
            let outings = outings(in: samples(of: runningStroll(seed: seed)))
            let pauses = zip(outings, outings.dropFirst()).map { $1.start - $0.end }.sorted()

            XCTAssertGreaterThan(outings.count, 200, seed)
            XCTAssertLessThanOrEqual(outings.map(\.duration).max() ?? 0, 8, seed)
            XCTAssertGreaterThanOrEqual(pauses.first ?? 0, 2 * GrassSpriteStroll.slotMargin - slack, seed)
            XCTAssertGreaterThan(pauses[pauses.count / 2], 20, seed)
        }
    }

    func testLookingAroundKeepsClearOfWalksToo() {
        let slack = 2 * Self.sampleInterval
        for seed in Self.seeds {
            let samples = samples(of: runningStroll(seed: seed))
            let busy = (outings(in: samples).map { ($0.start, $0.end) } + lookArounds(in: samples).map { ($0.start, $0.end) })
                .sorted { $0.0 < $1.0 }

            for (earlier, later) in zip(busy, busy.dropFirst()) {
                XCTAssertGreaterThanOrEqual(later.0 - earlier.1, 2 * GrassSpriteStroll.slotMargin - slack, "\(seed) at \(later.0)")
            }
        }
    }

    // MARK: - A varied pattern

    func testWalksVaryInLength() {
        for seed in Self.seeds {
            let lengths = outings(in: samples(of: runningStroll(seed: seed))).map { abs($0.displacement) }
            let shuffles = lengths.filter { $0 < 8 }.count
            let wanders = lengths.filter { $0 >= 20 }.count

            XCTAssertGreaterThan(Double(shuffles) / Double(lengths.count), 0.35, seed)
            XCTAssertGreaterThan(Double(wanders) / Double(lengths.count), 0.03, seed)
            XCTAssertLessThan(Double(wanders) / Double(lengths.count), 0.25, seed)
            XCTAssertLessThanOrEqual(lengths.max() ?? 0, 2 * GrassSpriteStroll.reach, seed)
        }
    }

    func testWalksVaryInSpeed() {
        for seed in Self.seeds {
            // Long enough that the pace shows, and in one stretch.
            let paces = outings(in: samples(of: runningStroll(seed: seed)))
                .filter { $0.path >= 15 && $0.stops.isEmpty && $0.turns == 0 }
                .map { Double($0.path) / $0.moving }

            XCTAssertGreaterThan(paces.count, 20, seed)
            XCTAssertGreaterThan(paces.max() ?? 0, 1.3 * (paces.min() ?? 0), seed)
            XCTAssertLessThanOrEqual(paces.max() ?? 0, Double(GrassSpriteStroll.walkSpeeds.upperBound), seed)
        }
    }

    func testSomeWalksHesitateOnTheWay() {
        // A stop shows up a sample or so longer or shorter than it is.
        let stopLengths = (GrassSpriteStroll.hesitations.lowerBound - 0.15)...(GrassSpriteStroll.hesitations.upperBound + 0.15)
        for seed in Self.seeds {
            let outings = outings(in: samples(of: runningStroll(seed: seed)))
            let hesitant = outings.filter { !$0.stops.isEmpty && $0.turns == 0 }

            XCTAssertGreaterThan(Double(hesitant.count) / Double(outings.count), 0.05, seed)
            XCTAssertLessThan(Double(hesitant.count) / Double(outings.count), 0.3, seed)
            for outing in hesitant {
                XCTAssertEqual(outing.stops.count, 1, "\(seed) at \(outing.start)")
                XCTAssertTrue(stopLengths.contains(outing.stops[0]), "\(seed) at \(outing.start) stopped for \(outing.stops[0])")
            }
        }
    }

    func testSomeWalksGoTooFarAndComeBack() {
        for seed in Self.seeds {
            let outings = outings(in: samples(of: runningStroll(seed: seed)))
            let turning = outings.filter { $0.turns > 0 }

            XCTAssertGreaterThan(Double(turning.count) / Double(outings.count), 0.05, seed)
            XCTAssertLessThan(Double(turning.count) / Double(outings.count), 0.25, seed)
            for outing in turning {
                XCTAssertEqual(outing.turns, 1, "\(seed) at \(outing.start)")
                // It comes back less far than it went.
                XCTAssertGreaterThan(outing.path, abs(outing.displacement), "\(seed) at \(outing.start)")
                XCTAssertLessThan(outing.path - abs(outing.displacement), 2 * GrassSpriteStroll.overshoots.upperBound + 0.001, "\(seed) at \(outing.start)")
            }
        }
    }

    func testSpriteSometimesLooksAroundWithoutMoving() {
        let lookLengths = (2 * GrassSpriteStroll.lookDurations.lowerBound - 0.15)...(2 * GrassSpriteStroll.lookDurations.upperBound + 0.15)
        for seed in Self.seeds {
            let looks = lookArounds(in: samples(of: runningStroll(seed: seed)))

            XCTAssertGreaterThan(looks.count, 20, seed)
            for look in looks {
                XCTAssertTrue(lookLengths.contains(look.end - look.start), "\(seed) at \(look.start)")
            }
        }
    }

    // MARK: - Facing and steps

    func testSpriteFacesTheWayItWalks() {
        for seed in Self.seeds {
            let samples = samples(of: runningStroll(seed: seed))
            var headings = Set<Bool>()

            for (previous, current) in zip(samples, samples.dropFirst()) where current.pose.xOffset != previous.pose.xOffset {
                let walksLeft = current.pose.xOffset < previous.pose.xOffset
                headings.insert(walksLeft)
                XCTAssertEqual(current.pose.facesLeft, walksLeft, "\(seed) at \(current.time)")
            }

            XCTAssertEqual(headings, [true, false], seed)
        }
    }

    func testSpriteKeepsItsHeadingBrieflyAfterArrivingThenLeavesItToTheMirrorPolicy() {
        // Every slot leaves more than this between the end of its outing and its own end.
        let shortestRestInSlot = GrassSpriteStroll.slotMargin - 1
        for seed in Self.seeds {
            let stroll = runningStroll(seed: seed)

            for outing in outings(in: samples(of: stroll)) {
                let arrival = Self.clockStart.addingTimeInterval(outing.end)
                let heading = stroll.pose(at: arrival).facesLeft
                let settled = arrival.addingTimeInterval(GrassSpriteStroll.headingHold + 2 * Self.sampleInterval)

                XCTAssertNotNil(heading, "\(seed) at \(outing.end)")
                XCTAssertEqual(stroll.pose(at: arrival.addingTimeInterval(shortestRestInSlot)).facesLeft, heading, "\(seed) at \(outing.end)")
                XCTAssertNil(stroll.pose(at: settled).facesLeft, "\(seed) at \(outing.end)")
            }
        }
    }

    func testSpriteOnlyHopsWhileItWalksOrTurns() {
        for seed in Self.seeds {
            let samples = samples(of: runningStroll(seed: seed))

            for (previous, current) in zip(samples, samples.dropFirst())
            where current.pose.xOffset == previous.pose.xOffset && current.pose.facesLeft == nil {
                XCTAssertEqual(current.pose.hop, 0, accuracy: 0.001, "\(seed) at \(current.time)")
            }
            XCTAssertEqual(samples.map(\.pose.hop).max() ?? 0, GrassSpriteStroll.hopHeight, accuracy: 0.2, seed)
        }
    }

    func testSpriteHopsAsItTurnsToLookAround() {
        for seed in Self.seeds {
            let samples = samples(of: runningStroll(seed: seed))

            for look in lookArounds(in: samples) {
                let hops = samples.filter { $0.time >= look.start && $0.time <= look.end }.map(\.pose.hop)
                XCTAssertGreaterThan(hops.max() ?? 0, GrassSpriteStroll.hopHeight / 2, "\(seed) at \(look.start)")
            }
        }
    }

    // MARK: - Helpers

    private struct Sample {
        let time: TimeInterval
        let date: Date
        let pose: Pose
    }

    /// One trip away from a resting spot, with any short stops on the way.
    private struct Outing {
        let start: TimeInterval
        var end: TimeInterval
        /// Points covered, and where that left the sprite from where it set out.
        var path: CGFloat = 0
        var displacement: CGFloat = 0
        var moving: TimeInterval = 0
        var stops: [TimeInterval] = []
        var turns = 0

        var duration: TimeInterval { end - start }
    }

    private struct LookAround {
        let start: TimeInterval
        let end: TimeInterval
    }

    private func runningStroll(
        seed: String,
        room: ClosedRange<CGFloat> = GrassSpriteStrollTests.fullRoom,
        reduceMotion: Bool = false
    ) -> GrassSpriteStroll {
        GrassSpriteStroll(
            seed: seed,
            clock: StrollClock(runningSince: Self.clockStart),
            room: room,
            reduceMotion: reduceMotion
        )
    }

    private func islandStroll(for session: SessionData, reduceMotion: Bool = false) -> GrassSpriteStroll {
        SpriteLayout.stroll(for: session, among: [session], totalWidth: Self.islandWidth, reduceMotion: reduceMotion)
    }

    private func samples(of stroll: GrassSpriteStroll) -> [Sample] {
        (0...Int(Self.sampledTime / Self.sampleInterval)).map { index in
            let time = TimeInterval(index) * Self.sampleInterval
            let date = Self.clockStart.addingTimeInterval(time)
            return Sample(time: time, date: date, pose: stroll.pose(at: date))
        }
    }

    private func sampleMidWalk(of stroll: GrassSpriteStroll) -> Sample? {
        let samples = samples(of: stroll)
        return zip(samples, samples.dropFirst())
            .first { $1.pose.hop > 0.5 && $1.pose.xOffset != $0.pose.xOffset }?.1
    }

    /// The trips in which the sprite's position changes, joining stretches a short stop apart.
    private func outings(in samples: [Sample]) -> [Outing] {
        let longestStop = 1.5
        var outings: [Outing] = []
        var current: Outing?
        var heading: CGFloat = 0
        var stoppedAt: TimeInterval?

        for (previous, sample) in zip(samples, samples.dropFirst()) {
            let step = sample.pose.xOffset - previous.pose.xOffset
            if step != 0 {
                var outing = current ?? Outing(start: previous.time, end: sample.time)
                if current == nil { heading = 0 }
                if let stoppedAt {
                    outing.stops.append(previous.time - stoppedAt)
                }
                stoppedAt = nil
                if heading != 0, (step < 0) != (heading < 0) { outing.turns += 1 }
                heading = step
                outing.path += abs(step)
                outing.displacement += step
                outing.moving += Self.sampleInterval
                outing.end = sample.time
                current = outing
            } else if let outing = current {
                stoppedAt = stoppedAt ?? previous.time
                if sample.time - outing.end > longestStop {
                    outings.append(outing)
                    current = nil
                    stoppedAt = nil
                }
            }
        }

        return outings
    }

    /// The times the sprite faces one way and then the other without leaving its spot.
    private func lookArounds(in samples: [Sample]) -> [LookAround] {
        var looks: [LookAround] = []
        var start: Sample?
        var facings = Set<Bool>()
        var moved = false

        for (previous, sample) in zip(samples, samples.dropFirst()) {
            if let facesLeft = sample.pose.facesLeft {
                if start == nil {
                    start = sample
                    facings = []
                    moved = false
                }
                facings.insert(facesLeft)
                moved = moved || sample.pose.xOffset != previous.pose.xOffset
            } else if let began = start {
                if !moved, facings.count == 2 {
                    looks.append(LookAround(start: began.time, end: sample.time))
                }
                start = nil
            }
        }

        return looks
    }
}
