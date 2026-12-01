import XCTest
@testable import notchi

@MainActor
final class SpritePlaceTests: XCTestCase {
    private typealias Area = GrassSpriteStroll.Area

    private static let clockStart = Date(timeIntervalSinceReferenceDate: 1_000)
    /// The island as the notch panel shows it at its standard size.
    private static let notchIsland = CGSize(width: 402, height: 150)
    private static let sampledTime: TimeInterval = 2 * 3600
    private static let sampleInterval: TimeInterval = 0.25

    // MARK: - Depth

    func testUnderTheNotchSpritesKeepToTheBandTheyArePlacedIn() {
        // As tall as the notch makes the island at either panel size, with the sprite size of each.
        let islands: [(height: CGFloat, spriteSize: CGFloat)] = [(150.2, 64), (154.4, 64), (187.75, 72), (193, 72)]

        for island in islands {
            XCTAssertEqual(
                SpriteLayout.depthBand(totalHeight: island.height, spriteSize: island.spriteSize),
                SessionData.spriteYOffsetBounds,
                "\(island.height)"
            )
        }
    }

    func testTallerIslandLetsSpritesClimbToASpritesHeightFromItsTop() {
        XCTAssertEqual(SpriteLayout.depthBand(totalHeight: 300, spriteSize: 64), -172...(-5))
    }

    func testFixedSpotKeepsItsDepthUnderTheNotch() {
        XCTAssertEqual(SpriteLayout.yOffset(yOffset: -37, band: SessionData.spriteYOffsetBounds), -37)
    }

    func testFixedSpotsSpreadOverTheBandOfATallerIsland() {
        let band: ClosedRange<CGFloat> = -205...(-5)

        XCTAssertEqual(SpriteLayout.yOffset(yOffset: -5, band: band), -5, accuracy: 0.001)
        XCTAssertEqual(SpriteLayout.yOffset(yOffset: -30, band: band), -105, accuracy: 0.001)
        XCTAssertEqual(SpriteLayout.yOffset(yOffset: -55, band: band), -205, accuracy: 0.001)
    }

    // MARK: - Spreading fixed spots

    func testSpreadLeavesSpritesWithRoomWhereTheyAre() {
        XCTAssertEqual(SpriteLayout.spread([-100, -20, 60], spacing: 48, within: -144...144), [-100, -20, 60])
        XCTAssertEqual(SpriteLayout.spread([12], spacing: 48, within: -144...144), [12])
        XCTAssertEqual(SpriteLayout.spread([], spacing: 48, within: -144...144), [])
    }

    func testSpreadMovesTwoSpritesApartByTheSameAmount() {
        XCTAssertEqual(SpriteLayout.spread([-10, 10], spacing: 48, within: -144...144), [-24, 24])
    }

    func testSpreadKeepsSpritesOnTheGrassAtItsEnds() {
        XCTAssertEqual(SpriteLayout.spread([120, 130, 140], spacing: 48, within: -144...144), [48, 96, 144])
        XCTAssertEqual(SpriteLayout.spread([-140, -130, -120], spacing: 48, within: -144...144), [-144, -96, -48])
    }

    func testSpreadSharesTheGrassEvenlyWhenSpritesCannotAllFit() {
        XCTAssertEqual(SpriteLayout.spread([-10, 0, 5, 10, 20], spacing: 48, within: -80...80), [-80, -40, 0, 40, 80])
    }

    // MARK: - Zooming out

    func testIslandShowsUpToFourSpritesAtFullSize() {
        for count in 0...4 {
            XCTAssertEqual(SpriteLayout.crowdScale(count: count), 1, "\(count)")
        }
    }

    func testIslandShrinksFiveToSevenSpritesToThreeQuarters() {
        for count in 5...7 {
            XCTAssertEqual(SpriteLayout.crowdScale(count: count), 0.75, "\(count)")
        }
    }

    func testIslandShrinksEightOrMoreSpritesOnceMoreAndNoFurther() {
        for count in [8, 9, 12, 40] {
            XCTAssertEqual(SpriteLayout.crowdScale(count: count), 0.625, "\(count)")
        }
    }

    func testCrowdedSpritesLandOnWholePointsOnBothBackingScalesAtBothPanelSizes() {
        for panelScale in [CGFloat(1), 1.25] {
            for count in [1, 5, 8] {
                let size = SpriteLayout.spriteSize(panelScale: panelScale, crowdScale: SpriteLayout.crowdScale(count: count))

                XCTAssertEqual(size.truncatingRemainder(dividingBy: 1), 0, "\(count) at \(panelScale)")
                XCTAssertEqual((size * 2).truncatingRemainder(dividingBy: 1), 0, "\(count) at \(panelScale)")
            }
        }
    }

    func testSpriteSizeIsTheProductOfItsScales() {
        XCTAssertEqual(SpriteLayout.spriteSize(panelScale: 1), 64)
        XCTAssertEqual(SpriteLayout.spriteSize(panelScale: 1.25), 72)
        XCTAssertEqual(SpriteLayout.spriteSize(panelScale: 1, crowdScale: 0.75), 48)
        XCTAssertEqual(SpriteLayout.spriteSize(panelScale: 1.25, crowdScale: 0.625), 45)
    }

    func testEverySpriteAndItsTapTargetGetTheSizeForTheIslandsCrowd() {
        // Both layers take a sprite's size from its place, so one size per place is one size for both.
        for panelScale in [CGFloat(1), 1.25] {
            for count in 1...9 {
                let places = SpriteLayout.places(for: makeSessions(count), islandSize: Self.notchIsland, panelScale: panelScale, reduceMotion: false)
                let expected = SpriteLayout.spriteSize(panelScale: panelScale, crowdScale: SpriteLayout.crowdScale(count: count))

                XCTAssertEqual(places.count, count)
                XCTAssertTrue(places.values.allSatisfy { $0.size == expected }, "\(count) at \(panelScale)")
            }
        }
    }

    func testSmallerSpritesLeaveEachOtherMoreRoom() {
        let homes = stride(from: CGFloat(-135), through: 135, by: 45).map { CGPoint(x: $0, y: -30) }
        let grass = SpriteLayout.grass(islandSize: Self.notchIsland, spriteSize: SpriteLayout.size)
        func widths(spriteSize: CGFloat) -> [CGFloat] {
            homes.indices.map { index in
                let room = GrassSpriteStroll.room(
                    home: homes[index],
                    neighbours: homes.enumerated().filter { $0.offset != index }.map(\.element),
                    grass: grass,
                    separation: SpriteLayout.separation(spriteSize: spriteSize)
                )
                return room.x.upperBound - room.x.lowerBound
            }
        }

        // Seven sprites 45 pt apart: at full size they are too close to step towards each other.
        XCTAssertEqual(homes.count, 7)
        XCTAssertEqual(widths(spriteSize: 64).dropFirst().dropLast(), [0, 0, 0, 0, 0])
        XCTAssertEqual(widths(spriteSize: 48).dropFirst().dropLast(), [9, 9, 9, 9, 9])
    }

    // MARK: - Keeping apart

    func testSevenSpritesWithFixedSpotsTooCloseStillNeverStandCloserThanTheSeparation() {
        // Two pairs and a trio that SessionData could have placed nearly on top of each other.
        let fixedSpots: [CGPoint] = [
            CGPoint(x: -140, y: -12), CGPoint(x: -131, y: -40), CGPoint(x: -40, y: -5), CGPoint(x: -22, y: -9),
            CGPoint(x: 70, y: -55), CGPoint(x: 84, y: -30), CGPoint(x: 96, y: -48),
        ]
        let separation = SpriteLayout.separation(spriteSize: SpriteLayout.size)
        let grass = SpriteLayout.grass(islandSize: Self.notchIsland, spriteSize: SpriteLayout.size)
        let homes = zip(SpriteLayout.spread(fixedSpots.map(\.x), spacing: separation, within: grass.x), fixedSpots)
            .map { CGPoint(x: $0, y: $1.y) }
        let places = makePlaces(homes: homes)

        XCTAssertTrue(places.allSatisfy(\.stroll.isActive))
        XCTAssertGreaterThanOrEqual(closestApproach(of: places), separation - 0.01)
    }

    func testSevenSessionsOnTheIslandNeverStandCloserThanTheSeparationOfTheirCrowdedSize() {
        let sessions = makeSessions(7)
        let places = SpriteLayout.places(for: sessions, islandSize: Self.notchIsland, panelScale: 1, reduceMotion: false)
        let crowdedSize: CGFloat = 48
        let separation = SpriteLayout.separation(spriteSize: crowdedSize)

        XCTAssertEqual(separation, 36)
        XCTAssertTrue(places.values.allSatisfy { $0.size == crowdedSize })
        XCTAssertGreaterThanOrEqual(closestApproach(of: Array(places.values)), separation - 0.01)
        // Standing still they keep that distance too.
        XCTAssertGreaterThanOrEqual(closestHomes(of: Array(places.values)), separation - 0.01)
    }

    func testSevenCrowdedSpritesStandSideBySideWithoutTheirFramesOverlapping() {
        // Seven as evenly as SessionData can place them on a 402 pt island: 48.24 pt apart.
        let spots = (0..<7).map { SpriteLayout.xOffset(xPosition: 0.05 + 0.15 * CGFloat($0), totalWidth: Self.notchIsland.width) }
        let size = SpriteLayout.spriteSize(panelScale: 1, crowdScale: SpriteLayout.crowdScale(count: 7))

        for (left, right) in zip(spots, spots.dropFirst()) {
            XCTAssertGreaterThanOrEqual(right - left, size)
        }
    }

    func testSpritesStayOnTheGrassOfATallerIsland() {
        let island = CGSize(width: 402, height: 320)
        let grass = SpriteLayout.grass(islandSize: island, spriteSize: SpriteLayout.size)
        let places = SpriteLayout.places(for: makeSessions(7), islandSize: island, panelScale: 1, reduceMotion: false)

        XCTAssertEqual(grass.y, -192...(-5))
        // A hair of slack for a sprite standing exactly on an edge.
        let slack: CGFloat = 0.001
        for place in places.values {
            let positions = sampleDates().map(place.position(at:))
            XCTAssertTrue(positions.allSatisfy { $0.x >= grass.x.lowerBound - slack && $0.x <= grass.x.upperBound + slack })
            XCTAssertTrue(positions.allSatisfy { $0.y >= grass.y.lowerBound - slack && $0.y <= grass.y.upperBound + slack })
        }
    }

    func testReduceMotionKeepsEverySpriteOnItsFixedSpot() {
        let places = SpriteLayout.places(for: makeSessions(7), islandSize: Self.notchIsland, panelScale: 1, reduceMotion: true)

        for place in places.values {
            XCTAssertFalse(place.stroll.isActive)
            XCTAssertTrue(sampleDates().allSatisfy { place.position(at: $0) == place.home })
        }
    }

    // MARK: - Following the stroll

    func testPlaceFollowsItsSpritesStrollSidewaysAndInDepth() throws {
        let session = SessionData(sessionId: "followed", cwd: "/tmp", sessionStartTime: Self.clockStart)
        let place = try XCTUnwrap(
            SpriteLayout.places(for: [session], islandSize: Self.notchIsland, panelScale: 1, reduceMotion: false)[session.id]
        )
        var spots = Set<[CGFloat]>()

        for date in sampleDates() {
            let pose = place.stroll.pose(at: date)
            let position = place.position(at: date)
            XCTAssertEqual(position, CGPoint(x: place.home.x + pose.xOffset, y: place.home.y + pose.yOffset))
            spots.insert([position.x, position.y])
        }
        XCTAssertGreaterThan(Set(spots.map { $0[0] }).count, 1)
        XCTAssertGreaterThan(Set(spots.map { $0[1] }).count, 1)
    }

    func testNeighboursSideBySideSwapWhichOneStandsInFront() {
        // Far enough apart sideways to be free in depth, and almost level, so either can be the nearer one.
        let places = makePlaces(homes: [CGPoint(x: -60, y: -30), CGPoint(x: 60, y: -26)])
        var nearer = Set<Int>()

        for date in sampleDates() {
            let depths = places.map { $0.position(at: date).y }
            if depths[0] != depths[1] {
                nearer.insert(depths[0] > depths[1] ? 0 : 1)
            }
        }
        XCTAssertEqual(nearer, [0, 1])
    }

    func testSamePlacesComeOutForTheSameSessions() {
        let sessions = makeSessions(7)

        XCTAssertEqual(
            SpriteLayout.places(for: sessions, islandSize: Self.notchIsland, panelScale: 1, reduceMotion: false),
            SpriteLayout.places(for: sessions.reversed(), islandSize: Self.notchIsland, panelScale: 1, reduceMotion: false)
        )
    }

    // MARK: - Helpers

    /// Sessions placed one after another, as the store places them.
    private func makeSessions(_ count: Int) -> [SessionData] {
        var sessions: [SessionData] = []
        for index in 0..<count {
            sessions.append(SessionData(
                sessionId: "place-\(index)-\(UUID().uuidString)",
                cwd: "/tmp",
                existingXPositions: sessions.map(\.spriteXPosition),
                sessionStartTime: Self.clockStart
            ))
        }
        return sessions
    }

    private func makePlaces(homes: [CGPoint]) -> [SpritePlace] {
        let separation = SpriteLayout.separation(spriteSize: SpriteLayout.size)
        let grass = SpriteLayout.grass(islandSize: Self.notchIsland, spriteSize: SpriteLayout.size)
        return homes.enumerated().map { index, home in
            SpritePlace(
                home: home,
                size: SpriteLayout.size,
                stroll: GrassSpriteStroll(
                    seed: "sprite-\(index)",
                    clock: StrollClock(runningSince: Self.clockStart),
                    room: GrassSpriteStroll.room(
                        home: home,
                        neighbours: homes.enumerated().filter { $0.offset != index }.map(\.element),
                        grass: grass,
                        separation: separation
                    ),
                    reduceMotion: false
                )
            )
        }
    }

    private func sampleDates() -> [Date] {
        stride(from: 0, through: Self.sampledTime, by: Self.sampleInterval).map(Self.clockStart.addingTimeInterval)
    }

    private func closestHomes(of places: [SpritePlace]) -> CGFloat {
        var closest = CGFloat.greatestFiniteMagnitude
        for first in places.indices {
            for second in places.indices where second > first {
                closest = min(closest, max(
                    abs(places[first].home.x - places[second].home.x),
                    abs(places[first].home.y - places[second].home.y)
                ))
            }
        }
        return closest
    }

    /// The least two sprites are ever apart, sideways or in depth, whichever is more.
    private func closestApproach(of places: [SpritePlace]) -> CGFloat {
        var closest = CGFloat.greatestFiniteMagnitude
        for date in sampleDates() {
            let positions = places.map { $0.position(at: date) }
            for first in positions.indices {
                for second in positions.indices where second > first {
                    closest = min(closest, max(
                        abs(positions[first].x - positions[second].x),
                        abs(positions[first].y - positions[second].y)
                    ))
                }
            }
        }
        return closest
    }
}
