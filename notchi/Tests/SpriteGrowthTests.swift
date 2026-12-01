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
