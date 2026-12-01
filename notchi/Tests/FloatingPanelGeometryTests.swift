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

    func testThePanelIsSizedInWholePointsThatNeverClipTheContent() {
        let size = FloatingPanelController.panelSize(naturalSize: natural, zoom: 0.87)

        XCTAssertEqual(size, CGSize(width: 383, height: 382))
        XCTAssertEqual(FloatingPanelController.panelSize(naturalSize: natural, zoom: 1), natural)
    }
}
