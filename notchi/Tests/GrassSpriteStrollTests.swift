import XCTest
@testable import notchi

@MainActor
final class GrassSpriteStrollTests: XCTestCase {
    private typealias Pose = GrassSpriteStroll.Pose
    private typealias Area = GrassSpriteStroll.Area

    private static let clockStart = Date(timeIntervalSinceReferenceDate: 1_000)
    private static let fullRoom = Area(
        x: -GrassSpriteStroll.reach.width...GrassSpriteStroll.reach.width,
        y: -GrassSpriteStroll.reach.height...GrassSpriteStroll.reach.height
    )
    private static let openGrass = Area(x: -180...180, y: -55...(-5))
    private static let separation: CGFloat = 48
    private static let seeds = ["session-a", "session-b", "claude:3f2c", "codex:17", "devin:9"]
    private static let sampleInterval: TimeInterval = 0.1
    private static let sampledTime: TimeInterval = 4 * 3600
    private static let islandSize = CGSize(width: 402, height: 150)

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

    func testWorkingSpriteThatStartsWaitingStopsWhereItStands() throws {
        let session = SessionData(sessionId: "needs-you", cwd: "/tmp", sessionStartTime: Self.clockStart)
        session.updateTask(.working)
        let working = try islandStroll(for: session)

        session.updateTask(.waiting)
        // The task change is the session's latest activity, so this is the moment its clock stopped.
        let stoppedAt = session.lastActivity
        let waiting = try islandStroll(for: session)
        let whereItStood = standing(where: working.pose(at: stoppedAt))

        XCTAssertTrue(working.isActive)
        XCTAssertFalse(waiting.isActive)
        for seconds in stride(from: 0.0, through: 3600, by: 7) {
            XCTAssertEqual(waiting.pose(at: stoppedAt.addingTimeInterval(seconds)), whereItStood)
        }
    }

    func testIslandStrollsIdleAndWorkingSpritesAndKeepsTheOthersStill() throws {
        for task in NotchiTask.allCases {
            let session = SessionData(sessionId: "island-\(task.rawValue)", cwd: "/tmp", sessionStartTime: Self.clockStart)
            session.updateTask(task)

            let stroll = try islandStroll(for: session)
            let spots = Set(samples(of: stroll).map { [$0.pose.xOffset, $0.pose.yOffset] })

            XCTAssertEqual(stroll.isActive, task.strolls, task.rawValue)
            XCTAssertEqual(spots.count > 1, task.strolls, task.rawValue)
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
        XCTAssertEqual(stopped.pose(at: midWalk.date), standing(where: midWalk.pose))
        for seconds in stride(from: 0.0, through: 3600, by: 7) {
            XCTAssertEqual(stopped.pose(at: midWalk.date.addingTimeInterval(seconds)), standing(where: midWalk.pose))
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
            let carriedOn = resumed.pose(at: resumedAt.addingTimeInterval(seconds))
            let uninterrupted = walking.pose(at: midWalk.date.addingTimeInterval(seconds))
            XCTAssertEqual(carriedOn.xOffset, uninterrupted.xOffset, accuracy: 0.001)
            XCTAssertEqual(carriedOn.yOffset, uninterrupted.yOffset, accuracy: 0.001)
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
        let rooms = [
            Self.fullRoom,
            Area(x: -20...0, y: 0...8),
            Area(x: 0...20, y: -8...0),
            Area(x: -7...13, y: -3...5),
            Area(x: -2...2, y: -1...1),
            Area(x: -20...20, y: 0...0),
            Area(x: 0...0, y: -8...8),
        ]
        for room in rooms {
            for seed in Self.seeds {
                let poses = samples(of: runningStroll(seed: seed, room: room)).map(\.pose)

                XCTAssertTrue(poses.allSatisfy { room.x.contains($0.xOffset) && room.y.contains($0.yOffset) }, "\(seed) left \(room)")
                XCTAssertGreaterThan(Set(poses.map { [$0.xOffset, $0.yOffset] }).count, 1, "\(seed) never moved in \(room)")
            }
        }
    }

    func testSpriteUsesItsRoomInBothDirections() {
        for seed in Self.seeds {
            let poses = samples(of: runningStroll(seed: seed)).map(\.pose)

            XCTAssertLessThan(poses.map(\.xOffset).min() ?? 0, -15, seed)
            XCTAssertGreaterThan(poses.map(\.xOffset).max() ?? 0, 15, seed)
            XCTAssertLessThan(poses.map(\.yOffset).min() ?? 0, -6, seed)
            XCTAssertGreaterThan(poses.map(\.yOffset).max() ?? 0, 6, seed)
        }
    }

    func testSpriteWithNoRoomNeverMoves() {
        let stroll = runningStroll(seed: "session-a", room: Area(x: -1...1, y: -1...1))

        XCTAssertFalse(stroll.isActive)
        XCTAssertTrue(samples(of: stroll).allSatisfy { $0.pose == Pose() })
    }

    func testRoomReachesALittleWayAllRoundOnOpenGrass() {
        let alone = GrassSpriteStroll.room(home: CGPoint(x: 0, y: -30), neighbours: [], grass: Self.openGrass, separation: Self.separation)
        let withFarNeighbours = GrassSpriteStroll.room(
            home: CGPoint(x: 0, y: -30),
            neighbours: [CGPoint(x: -150, y: -30), CGPoint(x: 120, y: -10)],
            grass: Self.openGrass,
            separation: Self.separation
        )

        XCTAssertEqual(alone, Self.fullRoom)
        XCTAssertEqual(withFarNeighbours, Self.fullRoom)
    }

    func testRoomEndsAtTheEdgesOfTheGrass() {
        let corner = GrassSpriteStroll.room(home: CGPoint(x: 180, y: -5), neighbours: [], grass: Self.openGrass, separation: Self.separation)
        let nearCorner = GrassSpriteStroll.room(home: CGPoint(x: -174, y: -52), neighbours: [], grass: Self.openGrass, separation: Self.separation)

        XCTAssertEqual(corner, Area(x: -20...0, y: -8...0))
        XCTAssertEqual(nearCorner, Area(x: -6...20, y: -3...8))
    }

    func testNeighboursSideBySideShareTheSpareGapBetweenThem() {
        let gap = Self.separation + 20
        let left = CGPoint(x: 0, y: -30)
        let right = CGPoint(x: gap, y: -22)

        let leftRoom = GrassSpriteStroll.room(home: left, neighbours: [right], grass: Self.openGrass, separation: Self.separation)
        let rightRoom = GrassSpriteStroll.room(home: right, neighbours: [left], grass: Self.openGrass, separation: Self.separation)

        // Each keeps to its own half sideways, which leaves both free in depth.
        XCTAssertEqual(leftRoom, Area(x: -20...10, y: -8...8))
        XCTAssertEqual(rightRoom, Area(x: -10...20, y: -8...8))
        XCTAssertEqual((gap + rightRoom.x.lowerBound) - leftRoom.x.upperBound, Self.separation)
    }

    func testNeighboursOneBehindTheOtherShareTheDepthAndMayPassSideways() {
        let grass = Area(x: -180...180, y: -200...(-5))
        let gap = Self.separation + 6
        let front = CGPoint(x: 0, y: -20)
        let back = CGPoint(x: 10, y: -20 - gap)

        let frontRoom = GrassSpriteStroll.room(home: front, neighbours: [back], grass: grass, separation: Self.separation)
        let backRoom = GrassSpriteStroll.room(home: back, neighbours: [front], grass: grass, separation: Self.separation)

        XCTAssertEqual(frontRoom, Area(x: -20...20, y: -3...8))
        XCTAssertEqual(backRoom, Area(x: -20...20, y: -8...3))
        XCTAssertEqual((front.y + frontRoom.y.lowerBound) - (back.y + backRoom.y.upperBound), Self.separation)
    }

    func testNeighboursAlreadyTooCloseTakeNoStepTowardsEachOther() {
        let home = CGPoint(x: 0, y: -30)
        let tooClose = CGPoint(x: Self.separation - 5, y: -40)

        let room = GrassSpriteStroll.room(home: home, neighbours: [tooClose], grass: Self.openGrass, separation: Self.separation)

        XCTAssertEqual(room, Area(x: -20...0, y: 0...8))
    }

    func testIslandKeepsAStrollingSpriteOnTheGrass() throws {
        let session = SessionData(sessionId: "on-the-grass", cwd: "/tmp", sessionStartTime: Self.clockStart)
        let place = try XCTUnwrap(islandPlace(for: session))
        let still = try XCTUnwrap(islandPlace(for: session, reduceMotion: true))
        let grass = SpriteLayout.grass(islandSize: Self.islandSize, ceiling: 0, spriteSize: SpriteLayout.size)

        // A hair of slack for a sprite standing exactly on an edge.
        let slack: CGFloat = 0.001
        let positions = samples(of: place.stroll).map { place.position(at: $0.date) }

        XCTAssertTrue(place.stroll.isActive)
        XCTAssertTrue(positions.allSatisfy { $0.x >= grass.x.lowerBound - slack && $0.x <= grass.x.upperBound + slack })
        XCTAssertTrue(positions.allSatisfy { $0.y >= grass.y.lowerBound - slack && $0.y <= grass.y.upperBound + slack })
        XCTAssertFalse(still.stroll.isActive)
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
            let lengths = outings(in: samples(of: runningStroll(seed: seed))).map(\.distance)
            let shuffles = lengths.filter { $0 < 8 }.count
            let wanders = lengths.filter { $0 >= 20 }.count

            XCTAssertGreaterThan(Double(shuffles) / Double(lengths.count), 0.35, seed)
            XCTAssertGreaterThan(Double(wanders) / Double(lengths.count), 0.03, seed)
            XCTAssertLessThan(Double(wanders) / Double(lengths.count), 0.25, seed)
            XCTAssertLessThanOrEqual(lengths.max() ?? 0, 2 * hypot(GrassSpriteStroll.reach.width, GrassSpriteStroll.reach.height), seed)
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
                XCTAssertGreaterThan(outing.path, outing.distance, "\(seed) at \(outing.start)")
                XCTAssertLessThan(outing.path - outing.distance, 2 * GrassSpriteStroll.overshoots.upperBound + 0.001, "\(seed) at \(outing.start)")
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

    func testSpriteWalkingStraightUpOrDownKeepsTheFacingItHad() {
        let noRoomSideways = Area(x: 0...0, y: -8...8)
        for seed in Self.seeds {
            let samples = samples(of: runningStroll(seed: seed, room: noRoomSideways))
            let moves = zip(samples, samples.dropFirst()).filter { $1.pose.yOffset != $0.pose.yOffset }

            XCTAssertGreaterThan(moves.count, 100, seed)
            XCTAssertTrue(moves.allSatisfy { $1.pose.facesLeft == nil }, seed)
        }
    }

    func testWalksSlantButStayMostlySideways() {
        for seed in Self.seeds {
            let samples = samples(of: runningStroll(seed: seed))
            let steps = zip(samples, samples.dropFirst())
                .map { (sideways: abs($1.pose.xOffset - $0.pose.xOffset), depth: abs($1.pose.yOffset - $0.pose.yOffset)) }
                .filter { $0.sideways > 0 || $0.depth > 0 }
            let slanted = steps.filter { $0.depth > 0 }.count
            let steep = steps.filter { $0.depth > $0.sideways }.count

            XCTAssertGreaterThan(Double(slanted) / Double(steps.count), 0.9, seed)
            XCTAssertLessThan(Double(steep) / Double(steps.count), 0.2, seed)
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
            where standing(where: current.pose) == standing(where: previous.pose) && current.pose.facesLeft == nil {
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
        /// Points covered, and how far that left the sprite from where it set out.
        var path: CGFloat = 0
        var sideways: CGFloat = 0
        var depth: CGFloat = 0
        var moving: TimeInterval = 0
        var stops: [TimeInterval] = []
        var turns = 0

        var duration: TimeInterval { end - start }
        var distance: CGFloat { hypot(sideways, depth) }
    }

    private struct LookAround {
        let start: TimeInterval
        let end: TimeInterval
    }

    private func runningStroll(
        seed: String,
        room: GrassSpriteStroll.Area = GrassSpriteStrollTests.fullRoom,
        reduceMotion: Bool = false
    ) -> GrassSpriteStroll {
        GrassSpriteStroll(
            seed: seed,
            clock: StrollClock(runningSince: Self.clockStart),
            room: room,
            reduceMotion: reduceMotion
        )
    }

    private func islandPlace(for session: SessionData, reduceMotion: Bool = false) -> SpritePlace? {
        SpriteLayout.places(for: [session], islandSize: Self.islandSize, panelScale: 1, reduceMotion: reduceMotion)[session.id]
    }

    private func islandStroll(for session: SessionData) throws -> GrassSpriteStroll {
        try XCTUnwrap(islandPlace(for: session)).stroll
    }

    /// The pose of a sprite standing still where `pose` has it.
    private func standing(where pose: Pose) -> Pose {
        Pose(xOffset: pose.xOffset, yOffset: pose.yOffset)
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
            .first { $1.pose.hop > 0.5 && standing(where: $1.pose) != standing(where: $0.pose) }?.1
    }

    /// The trips in which the sprite's position changes, joining stretches a short stop apart.
    private func outings(in samples: [Sample]) -> [Outing] {
        let longestStop = 1.5
        var outings: [Outing] = []
        var current: Outing?
        var heading = CGSize.zero
        var stoppedAt: TimeInterval?

        for (previous, sample) in zip(samples, samples.dropFirst()) {
            let step = CGSize(
                width: sample.pose.xOffset - previous.pose.xOffset,
                height: sample.pose.yOffset - previous.pose.yOffset
            )
            if step != .zero {
                var outing = current ?? Outing(start: previous.time, end: sample.time)
                if current == nil { heading = .zero }
                if let stoppedAt {
                    outing.stops.append(previous.time - stoppedAt)
                }
                stoppedAt = nil
                // Heading back the way it came.
                if step.width * heading.width + step.height * heading.height < 0 { outing.turns += 1 }
                heading = step
                outing.path += hypot(step.width, step.height)
                outing.sideways += step.width
                outing.depth += step.height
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
                moved = moved || standing(where: sample.pose) != standing(where: previous.pose)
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
