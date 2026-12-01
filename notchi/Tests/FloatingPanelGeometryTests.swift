import CoreGraphics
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

    func testThePanelIsSizedInWholePointsThatNeverClipTheContent() {
        let size = FloatingPanelController.panelSize(naturalSize: natural, zoom: 0.87)

        XCTAssertEqual(size, CGSize(width: 383, height: 382))
        XCTAssertEqual(FloatingPanelController.panelSize(naturalSize: natural, zoom: 1), natural)
    }
}
