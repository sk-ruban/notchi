import XCTest
@testable import notchi

@MainActor
final class GrassSpriteStrollTests: XCTestCase {
    private typealias Pose = GrassSpriteStroll.Pose

    private static let idleStart = Date(timeIntervalSinceReferenceDate: 1_000)
    private static let fullRoom = -GrassSpriteStroll.reach...GrassSpriteStroll.reach
    private static let seeds = ["session-a", "session-b", "claude:3f2c", "codex:17", "devin:9"]
    private static let sampleInterval: TimeInterval = 0.1
    private static let sampledIdleTime: TimeInterval = 4 * 3600
    private static let longestWalk = TimeInterval(2 * GrassSpriteStroll.reach / GrassSpriteStroll.walkSpeed)

    // MARK: - Only idle sprites stroll

    func testSessionRunsItsIdleClockOnlyWhileIdle() {
        let session = SessionData(sessionId: "idle-clock", cwd: "/tmp")
        XCTAssertTrue(session.idleClock.isRunning)

        for task in [NotchiTask.working, .waiting, .compacting, .sleeping] {
            session.updateTask(task)
            XCTAssertFalse(session.idleClock.isRunning, task.rawValue)

            session.updateTask(.idle)
            XCTAssertTrue(session.idleClock.isRunning, task.rawValue)
        }
    }

    func testIdleClockCountsOnlyTheTimeItRan() {
        var clock = IdleClock(runningSince: Self.idleStart)

        clock.setRunning(false, at: Self.idleStart.addingTimeInterval(30))
        XCTAssertEqual(clock.time(at: Self.idleStart.addingTimeInterval(500)), 30)

        clock.setRunning(true, at: Self.idleStart.addingTimeInterval(600))
        XCTAssertEqual(clock.time(at: Self.idleStart.addingTimeInterval(610)), 40)
    }

    func testSpriteThatStopsBeingIdleStaysWhereItStopped() throws {
        let walking = idleStroll(seed: "session-a")
        let midWalk = try XCTUnwrap(samples(of: walking).first { $0.pose.hop > 0.5 })
        var clock = IdleClock(runningSince: Self.idleStart)
        clock.setRunning(false, at: midWalk.date)

        let stopped = GrassSpriteStroll(seed: "session-a", clock: clock, room: Self.fullRoom, reduceMotion: false)

        XCTAssertFalse(stopped.isActive)
        XCTAssertEqual(stopped.pose(at: midWalk.date), Pose(xOffset: midWalk.pose.xOffset))
        for seconds in stride(from: 0.0, through: 3600, by: 7) {
            XCTAssertEqual(stopped.pose(at: midWalk.date.addingTimeInterval(seconds)), Pose(xOffset: midWalk.pose.xOffset))
        }
    }

    func testSpriteCarriesOnFromWhereItStoppedOnceIdleAgain() throws {
        let walking = idleStroll(seed: "session-a")
        let midWalk = try XCTUnwrap(samples(of: walking).first { $0.pose.hop > 0.5 })
        let backToIdle = midWalk.date.addingTimeInterval(900)
        var clock = IdleClock(runningSince: Self.idleStart)
        clock.setRunning(false, at: midWalk.date)
        clock.setRunning(true, at: backToIdle)

        let resumed = GrassSpriteStroll(seed: "session-a", clock: clock, room: Self.fullRoom, reduceMotion: false)

        XCTAssertTrue(resumed.isActive)
        XCTAssertEqual(resumed.pose(at: backToIdle), midWalk.pose)
        for seconds in stride(from: 0.0, through: 600, by: 0.5) {
            XCTAssertEqual(
                resumed.pose(at: backToIdle.addingTimeInterval(seconds)).xOffset,
                walking.pose(at: midWalk.date.addingTimeInterval(seconds)).xOffset,
                accuracy: 0.001
            )
        }
    }

    // MARK: - Reduce motion

    func testReduceMotionKeepsTheSpriteOnItsSpot() {
        for seed in Self.seeds {
            let stroll = idleStroll(seed: seed, reduceMotion: true)

            XCTAssertFalse(stroll.isActive, seed)
            XCTAssertTrue(samples(of: stroll).allSatisfy { $0.pose == Pose() }, seed)
        }
    }

    // MARK: - Bounds

    func testSpriteStaysInsideItsRoom() {
        let rooms: [ClosedRange<CGFloat>] = [Self.fullRoom, -20...0, 0...20, -7...13]
        for room in rooms {
            for seed in Self.seeds {
                let offsets = samples(of: idleStroll(seed: seed, room: room)).map(\.pose.xOffset)

                XCTAssertTrue(offsets.allSatisfy(room.contains), "\(seed) left \(room)")
                XCTAssertGreaterThan(Set(offsets).count, 1, "\(seed) never moved in \(room)")
            }
        }
    }

    func testSpriteWithNoRoomNeverMoves() {
        let stroll = idleStroll(seed: "session-a", room: -9...9)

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
        let totalWidth: CGFloat = 450
        let session = SessionData(sessionId: "on-the-grass", cwd: "/tmp", sessionStartTime: Self.idleStart)
        let home = SpriteLayout.xOffset(xPosition: session.spriteXPosition, totalWidth: totalWidth)
        // A hair of slack for a sprite standing exactly on the edge.
        let leftEdge = SpriteLayout.xOffset(xPosition: 0.05, totalWidth: totalWidth) - 0.001
        let rightEdge = SpriteLayout.xOffset(xPosition: 0.95, totalWidth: totalWidth) + 0.001
        let grass = leftEdge...rightEdge

        let stroll = SpriteLayout.stroll(for: session, among: [session], totalWidth: totalWidth, reduceMotion: false)
        let still = SpriteLayout.stroll(for: session, among: [session], totalWidth: totalWidth, reduceMotion: true)

        XCTAssertTrue(stroll.isActive)
        XCTAssertTrue(samples(of: stroll).allSatisfy { grass.contains(home + $0.pose.xOffset) })
        XCTAssertFalse(still.isActive)
    }

    // MARK: - Determinism

    func testPoseDependsOnlyOnTheSessionAndItsIdleClock() {
        let first = samples(of: idleStroll(seed: "session-a")).map(\.pose)
        let second = samples(of: idleStroll(seed: "session-a")).map(\.pose)
        let other = samples(of: idleStroll(seed: "session-b")).map(\.pose)

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, other)
    }

    func testSpriteStartsOutOnItsSpot() {
        for seed in Self.seeds {
            XCTAssertEqual(idleStroll(seed: seed).pose(at: Self.idleStart), Pose(), seed)
        }
    }

    // MARK: - Pauses dominate

    func testWalkingIsAFewPercentOfIdleTime() {
        for seed in Self.seeds {
            let walks = walks(in: samples(of: idleStroll(seed: seed)))
            let walked = walks.reduce(0) { $0 + $1.duration }
            let fraction = walked / Self.sampledIdleTime

            XCTAssertGreaterThan(fraction, 0.01, seed)
            XCTAssertLessThan(fraction, 0.05, seed)
        }
    }

    func testWalksAreShortAndPausesBetweenThemLong() {
        for seed in Self.seeds {
            let walks = walks(in: samples(of: idleStroll(seed: seed)))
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
            let samples = samples(of: idleStroll(seed: seed))
            var headings = Set<Bool>()

            for (previous, current) in zip(samples, samples.dropFirst()) where current.pose.xOffset != previous.pose.xOffset {
                let walksLeft = current.pose.xOffset < previous.pose.xOffset
                headings.insert(walksLeft)
                XCTAssertEqual(current.pose.facesLeft, walksLeft, "\(seed) at \(current.time)")
            }

            XCTAssertEqual(headings, [true, false], seed)
        }
    }

    func testSpriteOnlyHopsWhileItWalks() {
        for seed in Self.seeds {
            let samples = samples(of: idleStroll(seed: seed))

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

    private func idleStroll(
        seed: String,
        room: ClosedRange<CGFloat> = GrassSpriteStrollTests.fullRoom,
        reduceMotion: Bool = false
    ) -> GrassSpriteStroll {
        GrassSpriteStroll(
            seed: seed,
            clock: IdleClock(runningSince: Self.idleStart),
            room: room,
            reduceMotion: reduceMotion
        )
    }

    private func samples(of stroll: GrassSpriteStroll) -> [Sample] {
        (0...Int(Self.sampledIdleTime / Self.sampleInterval)).map { index in
            let time = TimeInterval(index) * Self.sampleInterval
            let date = Self.idleStart.addingTimeInterval(time)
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
