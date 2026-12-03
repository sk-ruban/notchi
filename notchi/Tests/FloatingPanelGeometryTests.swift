import AppKit
import XCTest
@testable import notchi

/// The pure geometry behind the floating panel: none of these need a window.
@MainActor
final class FloatingPanelGeometryTests: XCTestCase {
    private let natural = CGSize(width: 440, height: 438)

    // MARK: - Zoom

    func testAGripThatHasNotMovedKeepsTheZoom() {
        XCTAssertEqual(FloatingPanelController.zoom(from: 1.2, naturalSize: natural, draggedBy: .zero), 1.2, accuracy: 0.0001)
    }

    func testDraggingTheGripAlongTheDiagonalScalesByTheSameShare() {
        let offset = CGSize(width: natural.width * 0.2, height: natural.height * 0.2)

        XCTAssertEqual(FloatingPanelController.zoom(from: 1, naturalSize: natural, draggedBy: offset), 1.2, accuracy: 0.0001)
    }

    func testDraggingTheGripInwardsShrinksThePanel() {
        let offset = CGSize(width: -natural.width * 0.15, height: -natural.height * 0.15)

        XCTAssertEqual(FloatingPanelController.zoom(from: 1, naturalSize: natural, draggedBy: offset), 0.85, accuracy: 0.0001)
    }

    func testDraggingTheGripSidewaysOnlyCountsItsShareOfTheDiagonal() {
        let zoom = FloatingPanelController.zoom(from: 1, naturalSize: natural, draggedBy: CGSize(width: 88, height: 0))

        XCTAssertGreaterThan(zoom, 1.05)
        XCTAssertLessThan(zoom, 1.2)
    }

    func testTheGripCannotLeaveTheZoomRange() {
        let range = FloatingPanelController.zoomRange

        XCTAssertEqual(
            FloatingPanelController.zoom(from: 1, naturalSize: natural, draggedBy: CGSize(width: 4000, height: 4000)),
            range.upperBound
        )
        XCTAssertEqual(
            FloatingPanelController.zoom(from: 1, naturalSize: natural, draggedBy: CGSize(width: -4000, height: -4000)),
            range.lowerBound
        )
    }

    func testPassingCloseToTheNaturalSizeLandsOnIt() {
        // From 120% back to 102%.
        let offset = CGSize(width: -natural.width * 0.18, height: -natural.height * 0.18)

        XCTAssertEqual(FloatingPanelController.zoom(from: 1.2, naturalSize: natural, draggedBy: offset), 1)
    }

    // MARK: - Snapping

    private let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
    private let margin = FloatingPanelController.screenMargin

    private func dropped(x: CGFloat = 500, y: CGFloat = 300) -> CGRect {
        CGRect(x: x, y: y, width: 440, height: 438)
    }

    private func snapped(_ frame: CGRect) -> CGRect {
        FloatingPanelController.snappedFrame(frame, in: visible)
    }

    func testAPanelDroppedAwayFromEveryEdgeStaysWhereItIs() {
        XCTAssertEqual(snapped(dropped()), dropped())
    }

    func testEachEdgePullsInAPanelDroppedNextToIt() {
        XCTAssertEqual(snapped(dropped(x: 20)), dropped(x: margin))
        XCTAssertEqual(snapped(dropped(x: 1512 - 440 - 20)), dropped(x: 1512 - 440 - margin))
        XCTAssertEqual(snapped(dropped(y: 20)), dropped(y: margin))
        XCTAssertEqual(snapped(dropped(y: 944 - 438 - 20)), dropped(y: 944 - 438 - margin))
    }

    func testAPanelDroppedNearTwoEdgesLandsInTheCorner() {
        let left = margin, right = 1512 - 440 - margin, bottom = margin, top = 944 - 438 - margin

        XCTAssertEqual(snapped(dropped(x: 1512 - 440 - 9, y: 15)), dropped(x: right, y: bottom))
        XCTAssertEqual(snapped(dropped(x: 5, y: 3)), dropped(x: left, y: bottom))
        XCTAssertEqual(snapped(dropped(x: 2, y: 944 - 438 - 6)), dropped(x: left, y: top))
        XCTAssertEqual(snapped(dropped(x: 1512 - 440 - 24, y: 944 - 438 - 24)), dropped(x: right, y: top))
    }

    func testAPanelDroppedSlightlyPastAnEdgeComesBackIn() {
        XCTAssertEqual(snapped(dropped(x: -10)), dropped(x: margin))
    }

    func testAPanelJustOutOfReachOfAnEdgeIsLeftAlone() {
        let justOutOfReach = FloatingPanelController.snapDistance + 1

        XCTAssertEqual(snapped(dropped(x: justOutOfReach)), dropped(x: justOutOfReach))
        XCTAssertEqual(snapped(dropped(x: -justOutOfReach)), dropped(x: -justOutOfReach))
    }

    func testASnappedPanelIsAlreadyWhereItSettles() {
        let corner = snapped(dropped(x: 3, y: 3))

        XCTAssertEqual(snapped(corner), corner)
    }

    func testSnappingUsesTheScreenThePanelIsMostlyOn() {
        let laptop = (frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visibleFrame: CGRect(x: 0, y: 66, width: 1512, height: 883))
        let monitor = (frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440), visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415))
        let screens = [laptop, monitor]

        XCTAssertEqual(FloatingPanelController.visibleFrame(for: dropped(x: 900), among: screens), laptop.visibleFrame)
        XCTAssertEqual(FloatingPanelController.visibleFrame(for: dropped(x: 2000), among: screens), monitor.visibleFrame)
        // Straddling both, with the larger part on the monitor.
        XCTAssertEqual(FloatingPanelController.visibleFrame(for: dropped(x: 1512 - 100), among: screens), monitor.visibleFrame)
        XCTAssertEqual(FloatingPanelController.visibleFrame(for: dropped(x: 1512 - 300), among: screens), laptop.visibleFrame)
        XCTAssertNil(FloatingPanelController.visibleFrame(for: dropped(x: -5000), among: screens))
    }

    func testAPanelOnASecondScreenSnapsToThatScreensEdges() {
        let monitor = CGRect(x: 1512, y: 0, width: 2560, height: 1415)

        let settled = FloatingPanelController.snappedFrame(dropped(x: 1512 + 10, y: 300), in: monitor)

        XCTAssertEqual(settled, dropped(x: 1512 + margin, y: 300))
    }

    // MARK: - Anchor

    private func resized(
        _ frame: CGRect,
        to size: CGSize,
        anchor: FloatingPanelCorner,
        within screen: CGRect? = nil
    ) -> CGRect {
        FloatingPanelController.frame(resizing: frame, to: size, anchor: anchor, within: screen)
    }

    func testAResizeKeepsTheAnchoredCornerWhereItIs() {
        let frame = CGRect(x: 600, y: 200, width: 440, height: 438)
        let bigger = CGSize(width: 550, height: 548)

        let topLeft = resized(frame, to: bigger, anchor: .topLeft)
        XCTAssertEqual(CGPoint(x: topLeft.minX, y: topLeft.maxY), CGPoint(x: frame.minX, y: frame.maxY))

        let topRight = resized(frame, to: bigger, anchor: .topRight)
        XCTAssertEqual(CGPoint(x: topRight.maxX, y: topRight.maxY), CGPoint(x: frame.maxX, y: frame.maxY))

        let bottomLeft = resized(frame, to: bigger, anchor: .bottomLeft)
        XCTAssertEqual(CGPoint(x: bottomLeft.minX, y: bottomLeft.minY), CGPoint(x: frame.minX, y: frame.minY))

        let bottomRight = resized(frame, to: bigger, anchor: .bottomRight)
        XCTAssertEqual(CGPoint(x: bottomRight.maxX, y: bottomRight.minY), CGPoint(x: frame.maxX, y: frame.minY))

        for fitted in [topLeft, topRight, bottomLeft, bottomRight] {
            XCTAssertEqual(fitted.size, bigger)
        }
    }

    func testAPanelInTheBottomRightCornerCollapsesTowardsThatCorner() {
        let corner = CGRect(x: 1512 - 440 - margin, y: margin, width: 440, height: 438)

        let islandOnly = resized(corner, to: CGSize(width: 440, height: 167), anchor: .bottomRight, within: visible)

        XCTAssertEqual(islandOnly, CGRect(x: 1512 - 440 - margin, y: margin, width: 440, height: 167))
    }

    func testAResizeThatWouldLeaveTheScreenIsBroughtBackOntoIt() {
        let nearTheBottomRight = CGRect(x: 1000, y: 40, width: 440, height: 438)

        let grown = resized(nearTheBottomRight, to: CGSize(width: 616, height: 614), anchor: .topLeft, within: visible)

        XCTAssertEqual(grown, CGRect(x: 1512 - 616, y: 0, width: 616, height: 614))
    }

    func testAPanelBiggerThanTheScreenKeepsItsTopLeftCornerInSight() {
        let frame = CGRect(x: 600, y: 200, width: 440, height: 438)

        let huge = resized(frame, to: CGSize(width: 1600, height: 1000), anchor: .bottomRight, within: visible)

        XCTAssertEqual(huge.minX, visible.minX)
        XCTAssertEqual(huge.maxY, visible.maxY)
    }

    func testAPanelThatKeepsItsSizeIsLeftWhereItIsEvenPartlyOffScreen() {
        let halfOffTheRightEdge = CGRect(x: 1512 - 220, y: 300, width: 440, height: 438)

        XCTAssertEqual(
            resized(halfOffTheRightEdge, to: halfOffTheRightEdge.size, anchor: .topLeft, within: visible),
            halfOffTheRightEdge
        )
    }

    func testAPanelOnNoScreenIsResizedWithoutBeingMoved() {
        let frame = CGRect(x: -5000, y: 300, width: 440, height: 438)

        let fitted = resized(frame, to: CGSize(width: 440, height: 167), anchor: .topLeft, within: nil)

        XCTAssertEqual(fitted, CGRect(x: -5000, y: 571, width: 440, height: 167))
    }

    func testClampingMovesAPanelTheLeastItTakes() {
        let inside = dropped()
        XCTAssertEqual(FloatingPanelController.clamped(inside, to: visible), inside)

        XCTAssertEqual(FloatingPanelController.clamped(dropped(x: -30, y: -20), to: visible), dropped(x: 0, y: 0))
        XCTAssertEqual(
            FloatingPanelController.clamped(dropped(x: 1400, y: 800), to: visible),
            dropped(x: 1512 - 440, y: 944 - 438)
        )
    }

    func testThePanelHoldsOnToTheRightAndBottomEdgesItIsSnappedTo() {
        func anchor(_ frame: CGRect) -> FloatingPanelCorner {
            FloatingPanelController.anchor(for: frame, in: visible)
        }
        let left = margin, right = 1512 - 440 - margin, bottom = margin, top = 944 - 438 - margin

        XCTAssertEqual(anchor(dropped(x: right, y: bottom)), .bottomRight)
        XCTAssertEqual(anchor(dropped(x: left, y: bottom)), .bottomLeft)
        XCTAssertEqual(anchor(dropped(x: right, y: top)), .topRight)
        XCTAssertEqual(anchor(dropped(x: left, y: top)), .topLeft)
        XCTAssertEqual(anchor(dropped(x: right, y: 300)), .topRight, "the right edge alone")
        XCTAssertEqual(anchor(dropped(x: 500, y: bottom)), .bottomLeft, "the bottom edge alone")
        XCTAssertEqual(anchor(dropped()), .topLeft, "away from every edge")
        XCTAssertEqual(anchor(dropped(x: right - 3, y: bottom + 3)), .topLeft, "near the corner, but not snapped to it")
    }

    func testWhereAPanelSettlesDecidesItsAnchor() {
        let nearTheBottomRightCorner = dropped(x: 1512 - 440 - 9, y: 15)

        let settled = snapped(nearTheBottomRightCorner)

        XCTAssertEqual(FloatingPanelController.anchor(for: settled, in: visible), .bottomRight)
        XCTAssertEqual(FloatingPanelController.anchor(for: snapped(dropped()), in: visible), .topLeft)
    }

    func testTheGripSitsAcrossFromTheAnchor() {
        XCTAssertEqual(FloatingPanelCorner.topLeft.opposite, .bottomRight)
        XCTAssertEqual(FloatingPanelCorner.topRight.opposite, .bottomLeft)
        XCTAssertEqual(FloatingPanelCorner.bottomLeft.opposite, .topRight)
        XCTAssertEqual(FloatingPanelCorner.bottomRight.opposite, .topLeft)
        for corner in FloatingPanelCorner.allCases {
            XCTAssertEqual(FloatingPanelCorner(isRight: corner.isRight, isBottom: corner.isBottom), corner)
        }
    }

    func testPullingAGripAwayFromThePanelCountsAsOutwardsInEveryCorner() {
        let start = CGPoint(x: 800, y: 500)
        func pulled(_ corner: FloatingPanelCorner, toX x: CGFloat, y: CGFloat) -> CGSize {
            ResizeGripView.outwardOffset(from: start, to: CGPoint(x: x, y: y), corner: corner)
        }

        // On screen y grows upwards: the bottom-right grip is pulled out to the right and down.
        XCTAssertEqual(pulled(.bottomRight, toX: 830, y: 480), CGSize(width: 30, height: 20))
        XCTAssertEqual(pulled(.topLeft, toX: 770, y: 520), CGSize(width: 30, height: 20))
        XCTAssertEqual(pulled(.topRight, toX: 830, y: 520), CGSize(width: 30, height: 20))
        XCTAssertEqual(pulled(.bottomLeft, toX: 770, y: 480), CGSize(width: 30, height: 20))
        XCTAssertEqual(pulled(.topLeft, toX: 830, y: 480), CGSize(width: -30, height: -20), "pushed back in")
    }

    // MARK: - Click-through

    private let panelFrame = CGRect(x: 1000, y: 400, width: 550, height: 548)
    private let lockButton = CGRect(x: 19, y: 6, width: 32, height: 32)

    func testAScreenPointIsMeasuredFromThePanelsTopLeftCornerBeforeTheZoom() {
        let topLeft = FloatingPanelController.contentPoint(at: CGPoint(x: 1000, y: 948), panelFrame: panelFrame, zoom: 1.25)
        let inside = FloatingPanelController.contentPoint(at: CGPoint(x: 1125, y: 848), panelFrame: panelFrame, zoom: 1.25)

        XCTAssertEqual(topLeft, .zero)
        XCTAssertEqual(inside.x, 100, accuracy: 0.0001)
        XCTAssertEqual(inside.y, 80, accuracy: 0.0001)
    }

    func testTheCursorIsOverTheLockButtonOnlyInsideItsZoomedFrame() {
        func isOver(_ x: CGFloat, _ y: CGFloat, zoom: Double = 1.25) -> Bool {
            FloatingPanelController.isOverLockButton(
                CGPoint(x: x, y: y),
                lockButtonFrame: lockButton,
                panelFrame: panelFrame,
                zoom: zoom
            )
        }

        // At 125% the button covers 23.75...63.75 across and 7.5...47.5 down from the top-left corner.
        XCTAssertTrue(isOver(1000 + 44, 948 - 27))
        XCTAssertTrue(isOver(1000 + 62, 948 - 46))
        XCTAssertFalse(isOver(1000 + 66, 948 - 27), "just past its right edge")
        XCTAssertFalse(isOver(1000 + 44, 948 - 50), "just below it")
        XCTAssertFalse(isOver(1000 + 20, 948 - 27), "the panel's own inset, left of it")
        // The same screen point is on the button at 125% and past it at 100%.
        XCTAssertTrue(isOver(1000 + 60, 948 - 27))
        XCTAssertFalse(isOver(1000 + 60, 948 - 27, zoom: 1))
    }

    func testTheCursorOutsideThePanelIsNeverOverTheLockButton() {
        let acrossTheWholeScreen = CGRect(x: -5000, y: -5000, width: 10000, height: 10000)

        XCTAssertFalse(FloatingPanelController.isOverLockButton(
            CGPoint(x: 990, y: 960),
            lockButtonFrame: acrossTheWholeScreen,
            panelFrame: panelFrame,
            zoom: 1
        ))
    }

    // MARK: - Island

    // The band the opened notch gives its island, from the top of the header down.
    private func notchIslandHeight(headerHeight: CGFloat) -> CGFloat {
        NotchConstants.expandedContentHeight(notchHeight: headerHeight) * 0.3 + headerHeight
    }

    func testTheFloatingIslandIsAboutSixtyPercentTallerThanTheNotchs() {
        let notch = notchIslandHeight(headerHeight: 32)
        let floating = FloatingPanelContentView.islandHeight(headerHeight: 32, panelScale: 1)

        XCTAssertEqual(notch, 150.2, accuracy: 0.001)
        XCTAssertEqual(floating, 240.2, accuracy: 0.001)
        XCTAssertEqual(floating / notch, 1.6, accuracy: 0.01)
    }

    func testTheExtraGrassGrowsWithThePanelSize() {
        XCTAssertEqual(
            FloatingPanelContentView.islandHeight(headerHeight: 38, panelScale: 1.25),
            (notchIslandHeight(headerHeight: 38) + FloatingPanelContentView.extraIslandHeight) * 1.25,
            accuracy: 0.001
        )
    }

    func testTheWindowGrowsByTheExtraGrassInBothIslandModes() {
        func height(_ mode: ExpandedPanelMode) -> CGFloat {
            FloatingPanelContentView.contentHeight(mode: mode, headerHeight: 32, panelScale: 1)
        }

        // Header, extra grass, the panel as the notch lays it out, and the bottom inset.
        XCTAssertEqual(height(.full), 32 + 90 + 394 + 12)
        XCTAssertEqual(height(.islandOnly), 32 + 90 + 155 + 12)
        XCTAssertEqual(height(.compact), 32 + 394 + 12, "no island, so no extra grass")
    }

    func testCollapsingToTheIslandLeavesTheWholeIslandInSight() {
        let islandOnly = FloatingPanelContentView.contentHeight(mode: .islandOnly, headerHeight: 32, panelScale: 1)

        XCTAssertGreaterThan(islandOnly, FloatingPanelContentView.islandHeight(headerHeight: 32, panelScale: 1))
    }

    // MARK: - Hover

    // The floating window's island at the standard size.
    private let island = CGSize(width: 440, height: 240)

    private func sprite(_ id: String, xOffset: CGFloat, yOffset: CGFloat = 0) -> FloatingPanelHover.Target {
        FloatingPanelHover.Target(
            sessionId: id,
            frame: FloatingPanelHover.spriteFrame(xOffset: xOffset, yOffset: yOffset, spriteSize: 64, islandSize: island)
        )
    }

    func testASpriteStandsCentredOnTheIslandsBottomEdge() {
        XCTAssertEqual(
            FloatingPanelHover.spriteFrame(xOffset: 0, yOffset: 0, spriteSize: 64, islandSize: island),
            CGRect(x: 188, y: 176, width: 64, height: 64)
        )
    }

    func testASpriteMovesWithItsOffsets() {
        XCTAssertEqual(
            FloatingPanelHover.spriteFrame(xOffset: -100, yOffset: -20, spriteSize: 72, islandSize: island),
            CGRect(x: 84, y: 148, width: 72, height: 72)
        )
    }

    func testASpriteIsWhereTheIslandLaysItOut() {
        // A sprite a quarter of the way along the island's usable width.
        let xOffset = SpriteLayout.xOffset(xPosition: 0.25, totalWidth: island.width)

        let frame = FloatingPanelHover.spriteFrame(xOffset: xOffset, yOffset: 0, spriteSize: 64, islandSize: island)

        XCTAssertEqual(
            frame.midX,
            island.width * (SpriteLayout.leftMarginFraction + 0.25 * SpriteLayout.usableWidthFraction),
            accuracy: 0.0001
        )
        XCTAssertEqual(frame.maxY, island.height)
    }

    func testTheCursorHoversTheSpriteItIsOver() {
        let targets = FloatingPanelHover.Targets(sprites: [sprite("left", xOffset: -120), sprite("right", xOffset: 120)])

        XCTAssertEqual(targets.sessionId(at: CGPoint(x: 100, y: 202)), "left")
        XCTAssertEqual(targets.sessionId(at: CGPoint(x: 340, y: 202)), "right")
        XCTAssertNil(targets.sessionId(at: CGPoint(x: 220, y: 202)), "the grass between them")
        XCTAssertNil(targets.sessionId(at: CGPoint(x: 100, y: 142)), "above the sprite")
    }

    func testASpriteThatHasMovedSidewaysIsHoveredWhereItIsNow() {
        let strolled = FloatingPanelHover.Targets(sprites: [sprite("walker", xOffset: -120 + 90)])

        XCTAssertNil(strolled.sessionId(at: CGPoint(x: 80, y: 202)))
        XCTAssertEqual(strolled.sessionId(at: CGPoint(x: 190, y: 202)), "walker")
    }

    func testOverlappingSpritesHoverTheOneInFront() {
        // Back to front, as the island draws them.
        let targets = FloatingPanelHover.Targets(sprites: [sprite("behind", xOffset: 0, yOffset: -10), sprite("front", xOffset: 20)])

        XCTAssertEqual(targets.sessionId(at: CGPoint(x: 230, y: 202)), "front")
        XCTAssertEqual(targets.sessionId(at: CGPoint(x: 195, y: 182)), "behind")
    }

    func testTheCursorHoversTheSessionRowItIsOver() {
        let targets = FloatingPanelHover.Targets(
            rows: [
                FloatingPanelHover.Target(sessionId: "first", frame: CGRect(x: 19, y: 290, width: 402, height: 28)),
                FloatingPanelHover.Target(sessionId: "second", frame: CGRect(x: 19, y: 320, width: 402, height: 28)),
            ],
            rowsViewport: CGRect(x: 19, y: 290, width: 402, height: 200)
        )

        XCTAssertEqual(targets.sessionId(at: CGPoint(x: 100, y: 300)), "first")
        XCTAssertEqual(targets.sessionId(at: CGPoint(x: 100, y: 330)), "second")
        XCTAssertNil(targets.sessionId(at: CGPoint(x: 100, y: 319)), "the gap between two rows")
        XCTAssertNil(targets.sessionId(at: CGPoint(x: 100, y: 390)), "the empty list below them")
    }

    func testARowScrolledOutOfTheListCannotBeHovered() {
        let targets = FloatingPanelHover.Targets(
            rows: [
                FloatingPanelHover.Target(sessionId: "scrolled-away", frame: CGRect(x: 19, y: 260, width: 402, height: 28)),
                FloatingPanelHover.Target(sessionId: "showing", frame: CGRect(x: 19, y: 290, width: 402, height: 28)),
                FloatingPanelHover.Target(sessionId: "below-the-fold", frame: CGRect(x: 19, y: 500, width: 402, height: 28)),
            ],
            rowsViewport: CGRect(x: 19, y: 290, width: 402, height: 200)
        )

        XCTAssertNil(targets.sessionId(at: CGPoint(x: 100, y: 270)))
        XCTAssertEqual(targets.sessionId(at: CGPoint(x: 100, y: 300)), "showing")
        XCTAssertNil(targets.sessionId(at: CGPoint(x: 100, y: 510)))
    }

    func testNothingIsHoveredWithNothingToHover() {
        XCTAssertNil(FloatingPanelHover.Targets().sessionId(at: CGPoint(x: 100, y: 100)))
    }

    func testThePanelIsSizedInWholePointsThatNeverClipTheContent() {
        let size = FloatingPanelController.panelSize(naturalSize: natural, zoom: 0.87)

        XCTAssertEqual(size, CGSize(width: 383, height: 382))
        XCTAssertEqual(FloatingPanelController.panelSize(naturalSize: natural, zoom: 1), natural)
    }
}
