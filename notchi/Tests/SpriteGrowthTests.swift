import AppKit
import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class SpriteGrowthTests: XCTestCase {
    func testSpriteKeepsItsSizeWhileContextIsUnknown() {
        XCTAssertEqual(SpriteGrowth.scale(contextTokens: nil, contextWindowTokens: 200_000), 1)
    }

    func testSpriteKeepsItsSizeWithAnEmptyContext() {
        XCTAssertEqual(SpriteGrowth.scale(contextTokens: 0, contextWindowTokens: 200_000), 1)
    }

    func testSpriteGrowsWithTheContext() {
        XCTAssertEqual(SpriteGrowth.scale(contextTokens: 100_000, contextWindowTokens: 200_000), 1.2, accuracy: 0.0001)
    }

    func testFullContextIsTheBiggestSprite() {
        XCTAssertEqual(SpriteGrowth.scale(contextTokens: 200_000, contextWindowTokens: 200_000), 1.4, accuracy: 0.0001)
    }

    func testContextPastTheWindowDoesNotGrowFurther() {
        XCTAssertEqual(SpriteGrowth.scale(contextTokens: 900_000, contextWindowTokens: 200_000), 1.4, accuracy: 0.0001)
    }

    func testBrokenCountsNeverShrinkTheSprite() {
        XCTAssertEqual(SpriteGrowth.scale(contextTokens: -5_000, contextWindowTokens: 200_000), 1)
        XCTAssertEqual(SpriteGrowth.scale(contextTokens: 0, contextWindowTokens: 0), 1)
    }

    // Rendered for real: a sprite has to grow up and out from its feet, not from its middle.
    func testGrownSpriteKeepsItsFeetWhereTheyWere() throws {
        let canvas = 60
        let view = ZStack(alignment: .bottom) {
            Color.clear
            Color.red
                .frame(width: 20, height: 20)
                .modifier(SpriteGrowthEffect(scale: 1.4))
        }
        .frame(width: CGFloat(canvas), height: CGFloat(canvas))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))

        func isPainted(x: Int, fromBottom: Int) -> Bool {
            (bitmap.colorAt(x: x, y: canvas - 1 - fromBottom)?.alphaComponent ?? 0) > 0.5
        }

        // 20pt grown 1.4x is 28pt: still on the bottom edge, 8pt taller and 4pt wider on each side.
        XCTAssertTrue(isPainted(x: 30, fromBottom: 0))
        XCTAssertTrue(isPainted(x: 30, fromBottom: 26))
        XCTAssertFalse(isPainted(x: 30, fromBottom: 29))
        XCTAssertTrue(isPainted(x: 17, fromBottom: 10))
        XCTAssertFalse(isPainted(x: 14, fromBottom: 10))
    }

    func testNameLabelRisesAsMuchAsTheSpriteGrew() {
        let lift = SpriteGrowth.labelLift(scale: 1.4, spriteSize: 64, spriteYOffset: -5, islandHeight: 150)

        XCTAssertEqual(lift, 25.6, accuracy: 0.0001)
    }

    func testNameLabelStaysPutUnderASpriteThatHasNotGrown() {
        XCTAssertEqual(SpriteGrowth.labelLift(scale: 1, spriteSize: 64, spriteYOffset: -55, islandHeight: 150), 0)
    }

    // At the back of the island the label already rests 141pt up, so it can only rise the 9pt that are left.
    func testNameLabelStopsAtTheTopOfTheIsland() {
        let lift = SpriteGrowth.labelLift(scale: 1.4, spriteSize: 64, spriteYOffset: -55, islandHeight: 150)

        XCTAssertEqual(lift, 9, accuracy: 0.0001)
    }

    func testNameLabelNeverSinksOnAnIslandTooShortForIt() {
        XCTAssertEqual(SpriteGrowth.labelLift(scale: 1.4, spriteSize: 64, spriteYOffset: -55, islandHeight: 100), 0)
    }

    private func labelShift(_ side: SpriteNameLabelPosition.Side, scale: CGFloat = 1.4) -> CGSize {
        SpriteGrowth.labelShift(side: side, scale: scale, spriteSize: 64, spriteYOffset: -5, islandHeight: 150)
    }

    func testNameAboveAGrownSpriteRisesWithIt() {
        XCTAssertEqual(labelShift(.above).width, 0)
        XCTAssertEqual(labelShift(.above).height, -25.6, accuracy: 0.0001)
    }

    // A sprite grows from its feet, so they stay where the name hangs from.
    func testNameUnderAGrownSpriteStaysPut() {
        XCTAssertEqual(labelShift(.below), .zero)
    }

    // 64pt grown 1.4x is 12.8pt wider on each side.
    func testNameBesideAGrownSpriteIsPushedOutward() {
        XCTAssertEqual(labelShift(.left).width, -12.8, accuracy: 0.0001)
        XCTAssertEqual(labelShift(.left).height, 0)
        XCTAssertEqual(labelShift(.right).width, 12.8, accuracy: 0.0001)
        XCTAssertEqual(labelShift(.right).height, 0)
    }

    func testNameStaysPutAroundASpriteThatHasNotGrown() {
        for side in [SpriteNameLabelPosition.Side.above, .below, .left, .right] {
            XCTAssertEqual(labelShift(side, scale: 1), .zero, "\(side)")
        }
    }

    // MARK: - Under the notch

    private let spriteYOffsets = stride(from: CGFloat(-55), through: -5, by: 1)
    private let notchHeights: [CGFloat] = [24, 32, 38]
    private let panelScales: [CGFloat] = [1, 1.25]

    /// The island as the notch panel lays it out. The standard panel on a 32pt notch has a 150.2pt island
    /// whose top 40pt lie behind the notch and the header buttons.
    private func notchRoom(notchHeight: CGFloat = 32, panelScale: CGFloat = 1) -> SpriteRoom {
        let contentHeight = NotchConstants.expandedContentHeight(notchHeight: notchHeight)
        return SpriteRoom(
            placement: .notch,
            islandHeight: (contentHeight * 0.3 + notchHeight) * panelScale,
            ceiling: NotchContentView.islandCeiling(notchHeight: notchHeight, panelScale: panelScale),
            spriteSize: SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale)
        )
    }

    // 150.2 - 40 leaves 110.2pt under the ceiling, so a 64pt sprite's feet go no higher than 46.2pt.
    func testSpriteAtTheBackStandsUnderTheCeiling() {
        XCTAssertEqual(notchRoom().yOffset(-55), -46.2, accuracy: 0.0001)
        XCTAssertEqual(notchRoom().yOffset(-47), -46.2, accuracy: 0.0001)
    }

    func testSpriteAlreadyUnderTheCeilingStaysWhereItWasPlaced() {
        XCTAssertEqual(notchRoom().yOffset(-46), -46)
        XCTAssertEqual(notchRoom().yOffset(-5), -5)
    }

    func testOnlyTheBackOfTheStandardIslandMovesDown() throws {
        let moved = spriteYOffsets.map { notchRoom().yOffset($0) - $0 }.filter { $0 > 0 }

        XCTAssertEqual(moved.count, 9)
        XCTAssertEqual(try XCTUnwrap(moved.max()), 8.8, accuracy: 0.0001)
        // The large panel's island is tall enough for every place on it.
        XCTAssertTrue(spriteYOffsets.allSatisfy { notchRoom(panelScale: 1.25).yOffset($0) == $0 })
    }

    func testEverySpriteStandsBetweenTheCeilingAndTheBottomEdge() {
        for notchHeight in notchHeights {
            for panelScale in panelScales {
                let room = notchRoom(notchHeight: notchHeight, panelScale: panelScale)
                for spriteYOffset in spriteYOffsets {
                    let yOffset = room.yOffset(spriteYOffset)
                    let top = room.islandHeight + yOffset - room.spriteSize
                    let place = "notch \(notchHeight), panel \(panelScale), y \(spriteYOffset)"

                    XCTAssertGreaterThanOrEqual(top, room.ceiling - 0.0001, place)
                    XCTAssertLessThanOrEqual(yOffset, 0, place)
                    XCTAssertGreaterThanOrEqual(yOffset, spriteYOffset, place)
                }
            }
        }
    }

    // An island with less than a sprite's height under its ceiling: the sprite stops at the bottom edge.
    func testSpriteNeverStandsBelowTheBottomEdge() {
        let room = SpriteRoom(placement: .notch, islandHeight: 90, ceiling: 40, spriteSize: 64)

        XCTAssertEqual(room.yOffset(-55), 0)
        XCTAssertEqual(room.scale(contextScale: 1.4, spriteYOffset: -55), 1)
    }

    // Feet 5pt up leave 150.2 - 5 - 40 = 105.2pt under the ceiling, and a full sprite is 89.6pt tall.
    func testSpriteAtTheFrontGrowsAllTheWayUnderTheCeiling() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.4, spriteYOffset: -5), 1.4)
    }

    // Feet 40pt up leave 150.2 - 40 - 40 = 70.2pt for the 64pt sprite.
    func testSpriteFurtherBackStopsGrowingAtTheCeiling() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.4, spriteYOffset: -40), 70.2 / 64, accuracy: 0.0001)
    }

    // Moved down to stand right under the ceiling, it has no room left to grow into.
    func testSpriteAtTheBackKeepsItsOwnSize() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.4, spriteYOffset: -55), 1, accuracy: 0.0001)
        XCTAssertEqual(notchRoom().scale(contextScale: 1, spriteYOffset: -55), 1)
    }

    func testRoomUnderTheCeilingNeverGrowsASpritePastItsContext() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.1, spriteYOffset: -5), 1.1)
    }

    func testLowerCeilingLeavesLessRoomToGrow() {
        let room = SpriteRoom(placement: .notch, islandHeight: 150.2, ceiling: 50, spriteSize: 64)

        XCTAssertEqual(room.scale(contextScale: 1.4, spriteYOffset: -30), 70.2 / 64, accuracy: 0.0001)
        XCTAssertLessThan(
            room.scale(contextScale: 1.4, spriteYOffset: -30),
            notchRoom().scale(contextScale: 1.4, spriteYOffset: -30)
        )
    }

    func testNoGrownSpriteCrossesTheCeiling() {
        for notchHeight in notchHeights {
            for panelScale in panelScales {
                let room = notchRoom(notchHeight: notchHeight, panelScale: panelScale)
                for spriteYOffset in spriteYOffsets {
                    let scale = room.scale(contextScale: 1.4, spriteYOffset: spriteYOffset)
                    let top = room.islandHeight + room.yOffset(spriteYOffset) - room.spriteSize * scale
                    let place = "notch \(notchHeight), panel \(panelScale), y \(spriteYOffset)"

                    XCTAssertGreaterThanOrEqual(scale, 1, place)
                    XCTAssertLessThanOrEqual(scale, 1.4, place)
                    XCTAssertGreaterThanOrEqual(top, room.ceiling - 0.0001, place)
                }
            }
        }
    }

    func testFloatingIslandLeavesEverySpriteWhereItWasAndLetsItGrowAllTheWay() {
        let room = SpriteRoom(placement: .floating, islandHeight: 150.2, ceiling: 40, spriteSize: 64)

        for spriteYOffset in spriteYOffsets {
            XCTAssertEqual(room.yOffset(spriteYOffset), spriteYOffset)
            XCTAssertEqual(room.scale(contextScale: 1.4, spriteYOffset: spriteYOffset), 1.4)
        }
    }

    func testSessionStandsAndGrowsWhereItWasPlacedOnTheIsland() {
        let session = SessionData(sessionId: "half-full", provider: .claude, cwd: "/tmp/project")
        session.updateContextTokens(100_000)
        let room = notchRoom()

        XCTAssertEqual(room.yOffset(for: session), room.yOffset(session.spriteYOffset))
        XCTAssertEqual(
            room.scale(for: session),
            room.scale(contextScale: 1.2, spriteYOffset: session.spriteYOffset),
            accuracy: 0.0001
        )
    }

    func testSessionGrowsAgainstItsOwnWindow() {
        let session = SessionData(sessionId: "growing", provider: .claude, cwd: "/tmp/project")
        XCTAssertEqual(SpriteGrowth.scale(for: session), 1)

        session.updateContextTokens(100_000)
        XCTAssertEqual(SpriteGrowth.scale(for: session), 1.2, accuracy: 0.0001)

        // Past 200k the session is taken as a 1M window, so the same sprite is a quarter full again.
        session.updateContextTokens(250_000)
        XCTAssertEqual(SpriteGrowth.scale(for: session), 1.1, accuracy: 0.0001)
    }
}
