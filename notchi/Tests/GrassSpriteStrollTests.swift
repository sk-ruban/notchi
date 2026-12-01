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
    private static let longestWalk = TimeInterval(2 * GrassSpriteStroll.reach / GrassSpriteStroll.walkSpeed)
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
        let midWalk = try XCTUnwrap(samples(of: walking).first { $0.pose.hop > 0.5 })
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
        let midWalk = try XCTUnwrap(samples(of: walking).first { $0.pose.hop > 0.5 })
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
        let rooms: [ClosedRange<CGFloat>] = [Self.fullRoom, -20...0, 0...20, -7...13]
        for room in rooms {
            for seed in Self.seeds {
                let offsets = samples(of: runningStroll(seed: seed, room: room)).map(\.pose.xOffset)

                XCTAssertTrue(offsets.allSatisfy(room.contains), "\(seed) left \(room)")
                XCTAssertGreaterThan(Set(offsets).count, 1, "\(seed) never moved in \(room)")
            }
        }
    }

    func testSpriteWithNoRoomNeverMoves() {
        let stroll = runningStroll(seed: "session-a", room: -9...9)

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

    func testWalkingIsAFewPercentOfTheTimeASpriteMayStroll() {
        for seed in Self.seeds {
            let walks = walks(in: samples(of: runningStroll(seed: seed)))
            let walked = walks.reduce(0) { $0 + $1.duration }
            let fraction = walked / Self.sampledTime

            XCTAssertGreaterThan(fraction, 0.01, seed)
            XCTAssertLessThan(fraction, 0.05, seed)
        }
    }

    func testWalksAreShortAndPausesBetweenThemLong() {
        for seed in Self.seeds {
            let walks = walks(in: samples(of: runningStroll(seed: seed)))
            let pauses = zip(walks, walks.dropFirst()).map { $1.start - $0.end }

            XCTAssertGreaterThan(walks.count, 100, seed)
            // Sampling can stretch a walk by one sample at each end.
            XCTAssertLessThanOrEqual(walks.map(\.duration).max() ?? 0, Self.longestWalk + 2 * Self.sampleInterval, seed)
            XCTAssertGreaterThanOrEqual(pauses.min() ?? 0, 10, seed)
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
        // Every slot leaves at least this long between the end of its walk and its own end.
        let shortestRestInSlot = 4.0
        for seed in Self.seeds {
            let stroll = runningStroll(seed: seed)

            for walk in walks(in: samples(of: stroll)) {
                let arrival = Self.clockStart.addingTimeInterval(walk.end)
                let heading = stroll.pose(at: arrival).facesLeft
                let settled = arrival.addingTimeInterval(GrassSpriteStroll.headingHold + 2 * Self.sampleInterval)

                XCTAssertNotNil(heading, "\(seed) at \(walk.end)")
                XCTAssertEqual(stroll.pose(at: arrival.addingTimeInterval(shortestRestInSlot)).facesLeft, heading, "\(seed) at \(walk.end)")
                XCTAssertNil(stroll.pose(at: settled).facesLeft, "\(seed) at \(walk.end)")
            }
        }
    }

    func testSpriteOnlyHopsWhileItWalks() {
        for seed in Self.seeds {
            let samples = samples(of: runningStroll(seed: seed))

            for (previous, current) in zip(samples, samples.dropFirst()) where current.pose.xOffset == previous.pose.xOffset {
                XCTAssertEqual(current.pose.hop, 0, accuracy: 0.001, "\(seed) at \(current.time)")
            }
            XCTAssertEqual(samples.map(\.pose.hop).max() ?? 0, GrassSpriteStroll.hopHeight, accuracy: 0.2, seed)
        }
    }

    // MARK: - Helpers

    private struct Sample {
        let time: TimeInterval
        let date: Date
        let pose: Pose
    }

    private struct Walk {
        let start: TimeInterval
        let end: TimeInterval
        var duration: TimeInterval { end - start }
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

    /// The stretches in which the sprite's position changes from one sample to the next.
    private func walks(in samples: [Sample]) -> [Walk] {
        var walks: [Walk] = []
        var start: TimeInterval?

        for (previous, current) in zip(samples, samples.dropFirst()) {
            let isMoving = current.pose.xOffset != previous.pose.xOffset
            if isMoving, start == nil {
                start = previous.time
            } else if !isMoving, let walkStart = start {
                walks.append(Walk(start: walkStart, end: previous.time))
                start = nil
            }
        }

        return walks
    }
}
