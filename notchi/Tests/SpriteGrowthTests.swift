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

    /// The standard panel on a 32pt notch: a 150.2pt island whose top 32pt lie behind the notch.
    private func notchRoom(notchHeight: CGFloat = 32, panelScale: CGFloat = 1) -> SpriteGrowthRoom {
        let contentHeight = NotchConstants.expandedContentHeight(notchHeight: notchHeight)
        return SpriteGrowthRoom(
            placement: .notch,
            islandHeight: (contentHeight * 0.3 + notchHeight) * panelScale,
            notchHeight: notchHeight,
            spriteSize: SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale)
        )
    }

    // Feet 5pt up leave 150.2 - 5 - 32 - 2 = 111.2pt under the notch, and a full sprite is 89.6pt tall.
    func testSpriteAtTheFrontGrowsAllTheWayUnderTheNotch() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.4, spriteYOffset: -5), 1.4)
    }

    // Feet 40pt up leave 150.2 - 40 - 32 - 2 = 76.2pt for the 64pt sprite.
    func testSpriteFurtherBackStopsGrowingBeforeTheNotch() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.4, spriteYOffset: -40), 76.2 / 64, accuracy: 0.0001)
    }

    // Feet 55pt up leave 61.2pt, less than the sprite's own 64pt.
    func testSpriteAtTheBackKeepsItsOwnSize() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.4, spriteYOffset: -55), 1)
        XCTAssertEqual(notchRoom().scale(contextScale: 1, spriteYOffset: -55), 1)
    }

    func testRoomUnderTheNotchNeverGrowsASpritePastItsContext() {
        XCTAssertEqual(notchRoom().scale(contextScale: 1.1, spriteYOffset: -5), 1.1)
    }

    func testTallerNotchLeavesLessRoomToGrow() {
        let scale = notchRoom(notchHeight: 38).scale(contextScale: 1.4, spriteYOffset: -40)

        XCTAssertEqual(scale, (154.4 - 40 - 38 - 2) / 64, accuracy: 0.0001)
        XCTAssertLessThan(scale, notchRoom().scale(contextScale: 1.4, spriteYOffset: -40))
    }

    func testNoGrownSpriteReachesTheNotch() {
        for notchHeight in [24, 32, 38] as [CGFloat] {
            for panelScale in [1, 1.25] as [CGFloat] {
                let room = notchRoom(notchHeight: notchHeight, panelScale: panelScale)
                for spriteYOffset in stride(from: CGFloat(-55), through: -5, by: 1) {
                    let scale = room.scale(contextScale: 1.4, spriteYOffset: spriteYOffset)
                    let top = room.islandHeight + spriteYOffset - room.spriteSize * scale
                    let place = "notch \(notchHeight), panel \(panelScale), y \(spriteYOffset)"

                    XCTAssertGreaterThanOrEqual(scale, 1, place)
                    XCTAssertLessThanOrEqual(scale, 1.4, place)
                    // Only a sprite that has not grown may stand closer: that is where it was placed.
                    if scale > 1 {
                        XCTAssertGreaterThanOrEqual(top, notchHeight + SpriteGrowth.notchClearance - 0.0001, place)
                    }
                }
            }
        }
    }

    func testFloatingIslandLetsEverySpriteGrowAllTheWay() {
        let room = SpriteGrowthRoom(placement: .floating, islandHeight: 150.2, notchHeight: 32, spriteSize: 64)

        for spriteYOffset in stride(from: CGFloat(-55), through: -5, by: 1) {
            XCTAssertEqual(room.scale(contextScale: 1.4, spriteYOffset: spriteYOffset), 1.4)
        }
    }

    func testSessionIsCappedWhereItStandsOnTheIsland() {
        let session = SessionData(sessionId: "half-full", provider: .claude, cwd: "/tmp/project")
        session.updateContextTokens(100_000)
        let limit = SpriteGrowth.notchScaleLimit(
            spriteSize: 64,
            spriteYOffset: session.spriteYOffset,
            islandHeight: 150.2,
            notchHeight: 32
        )

        XCTAssertEqual(notchRoom().scale(for: session), min(1.2, limit), accuracy: 0.0001)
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
