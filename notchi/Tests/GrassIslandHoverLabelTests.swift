import AppKit
import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class GrassIslandHoverLabelTests: XCTestCase {
    func testHoveredSpriteShowsTheClaudeSessionName() {
        let session = SessionData(sessionId: "named", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(GrassIslandView.hoverLabel(for: session), "billing-fix")
    }

    func testHoveredSpriteWithoutANameShowsItsFolder() {
        let session = SessionData(sessionId: "unnamed", provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(GrassIslandView.hoverLabel(for: session), session.projectName)
    }

    // MARK: - Placement

    /// The standard panel on a 32pt notch: a 150pt island whose top 32pt lie behind the notch.
    private let islandHeight: CGFloat = 150
    private let notchHeight: CGFloat = 32
    private let labelHeight = SpriteNameLabelPosition.labelHeight(panelScale: 1)
    /// Every height `SessionData` can give a sprite, from the back of the island to the front.
    private let spriteYOffsets = stride(from: CGFloat(-55), through: -5, by: 1)

    private func position(
        _ placement: IslandPlacement,
        spriteX: CGFloat = 40,
        spriteYOffset: CGFloat,
        spriteSize: CGFloat = 64,
        labelHeight: CGFloat? = nil
    ) -> SpriteNameLabelPosition {
        SpriteNameLabelPosition.resolve(
            placement: placement,
            spriteX: spriteX,
            spriteYOffset: spriteYOffset,
            spriteSize: spriteSize,
            labelHeight: labelHeight ?? self.labelHeight
        )
    }

    func testFloatingIslandKeepsTheNameAboveTheSprite() {
        for spriteYOffset in spriteYOffsets {
            XCTAssertEqual(
                position(.floating, spriteYOffset: spriteYOffset),
                SpriteNameLabelPosition(side: .above, offset: CGSize(width: 40, height: spriteYOffset - 66))
            )
        }
    }

    // Above a sprite at the back, the name would start 12pt from the top of the island: inside the notch.
    func testNotchIslandPutsTheNameUnderTheFeet() {
        XCTAssertEqual(
            position(.notch, spriteYOffset: -55),
            SpriteNameLabelPosition(side: .below, offset: CGSize(width: 40, height: -53))
        )
    }

    // The 17pt label takes 21pt with the gap on each side of it.
    func testNameUnderTheFeetNeedsRoomAboveTheBottomEdge() {
        XCTAssertEqual(position(.notch, spriteYOffset: -21).side, .below)
        XCTAssertNotEqual(position(.notch, spriteYOffset: -20).side, .below)
    }

    func testFrontSpriteShowsItsNameBesideItTowardTheMiddle() {
        XCTAssertEqual(
            position(.notch, spriteX: -120, spriteYOffset: -5),
            SpriteNameLabelPosition(side: .right, offset: CGSize(width: -86, height: -5))
        )
        XCTAssertEqual(
            position(.notch, spriteX: 120, spriteYOffset: -5),
            SpriteNameLabelPosition(side: .left, offset: CGSize(width: 86, height: -5))
        )
    }

    func testNotchIslandKeepsTheNameBetweenTheNotchAndTheBottomEdge() {
        for (spriteSize, panelScale) in [(CGFloat(64), CGFloat(1)), (72, 1.25)] {
            let labelHeight = SpriteNameLabelPosition.labelHeight(panelScale: panelScale)
            for spriteYOffset in spriteYOffsets {
                let position = position(
                    .notch,
                    spriteYOffset: spriteYOffset,
                    spriteSize: spriteSize,
                    labelHeight: labelHeight
                )
                // Both measured up from the island's bottom edge.
                let bottom = position.side == .below ? -position.offset.height - labelHeight : -position.offset.height
                let top = bottom + labelHeight

                XCTAssertGreaterThanOrEqual(bottom, SpriteNameLabelPosition.gap, "y \(spriteYOffset)")
                XCTAssertLessThanOrEqual(top, islandHeight * panelScale - notchHeight, "y \(spriteYOffset)")
            }
        }
    }

    // Rendered for real: the label has to hang from the point it is given, and fit the room kept for it.
    func testNameLabelHangsFromItsAnchor() throws {
        let canvas = CGSize(width: 240, height: 100)

        func paintedBounds(_ position: SpriteNameLabelPosition, panelScale: CGFloat = 1) throws -> CGRect {
            let view = ZStack(alignment: .bottom) {
                Color.clear
                SpriteNameLabel(name: "billing-fix", position: position)
            }
            .frame(width: canvas.width, height: canvas.height)
            .environment(\.panelScale, panelScale)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))

            var bounds = CGRect.null
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return try XCTUnwrap(bounds.isNull ? nil : bounds)
        }

        // The anchor of each: 40pt up from the bottom edge, 20pt right of the middle.
        let offset = CGSize(width: 20, height: -40)
        let above = try paintedBounds(SpriteNameLabelPosition(side: .above, offset: offset))
        let below = try paintedBounds(SpriteNameLabelPosition(side: .below, offset: offset))
        let left = try paintedBounds(SpriteNameLabelPosition(side: .left, offset: offset))
        let right = try paintedBounds(SpriteNameLabelPosition(side: .right, offset: offset))

        XCTAssertEqual(above.maxY, 60, accuracy: 1)
        XCTAssertEqual(above.midX, 140, accuracy: 1)
        XCTAssertEqual(below.minY, 60, accuracy: 1)
        XCTAssertEqual(below.midX, 140, accuracy: 1)
        XCTAssertEqual(left.maxX, 140, accuracy: 1)
        XCTAssertEqual(left.maxY, 60, accuracy: 1)
        XCTAssertEqual(right.minX, 140, accuracy: 1)
        XCTAssertEqual(right.maxY, 60, accuracy: 1)

        XCTAssertLessThanOrEqual(below.height, labelHeight)
        let enlarged = try paintedBounds(SpriteNameLabelPosition(side: .below, offset: offset), panelScale: 1.25)
        XCTAssertLessThanOrEqual(enlarged.height, SpriteNameLabelPosition.labelHeight(panelScale: 1.25))
    }
}
