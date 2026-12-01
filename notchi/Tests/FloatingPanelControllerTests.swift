import AppKit
import XCTest
@testable import notchi

@MainActor
final class FloatingPanelControllerTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "FloatingPanelControllerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testStartsUnlockedAndFullyOpaque() {
        let controller = FloatingPanelController(defaults: defaults, frameAutosaveName: nil)

        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.isLocked)
        XCTAssertEqual(controller.opacity, 1)
    }

    func testLockAndOpacitySurviveARelaunch() {
        let controller = FloatingPanelController(defaults: defaults, frameAutosaveName: nil)
        controller.setLocked(true)
        controller.setOpacity(0.7)

        let relaunched = FloatingPanelController(defaults: defaults, frameAutosaveName: nil)

        XCTAssertTrue(relaunched.isLocked)
        XCTAssertEqual(relaunched.opacity, 0.7)
    }

    func testOpacityNeverDropsBelowTheMinimumOrAboveOne() {
        let controller = FloatingPanelController(defaults: defaults, frameAutosaveName: nil)

        controller.setOpacity(0.05)
        XCTAssertEqual(controller.opacity, FloatingPanelController.minimumOpacity)

        controller.setOpacity(4)
        XCTAssertEqual(controller.opacity, 1)
    }

    func testRestoreDoesNothingWhenThePanelWasHiddenAtQuit() {
        let controller = FloatingPanelController(defaults: defaults, frameAutosaveName: nil)

        controller.restoreIfNeeded()

        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(controller.panel)
    }

    func testShowingAppliesTheLockAndOpacityAndRemembersItWasOpen() throws {
        let controller = FloatingPanelController(defaults: defaults, frameAutosaveName: nil)
        controller.setLocked(true)
        controller.setOpacity(0.5)

        controller.show()
        defer { controller.hide() }
        let panel = try XCTUnwrap(controller.panel)

        XCTAssertTrue(controller.isVisible)
        XCTAssertFalse(panel.isMovable)
        XCTAssertFalse(panel.isMovableByWindowBackground)
        XCTAssertEqual(panel.alphaValue, 0.5, accuracy: 0.001)
        XCTAssertTrue(defaults.bool(forKey: AppSettings.floatingPanelVisibleKey))
    }

    func testHidingForgetsItWasOpen() {
        let controller = FloatingPanelController(defaults: defaults, frameAutosaveName: nil)
        controller.show()

        controller.hide()

        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(defaults.bool(forKey: AppSettings.floatingPanelVisibleKey))
    }

    func testResizingKeepsTheTopLeftCorner() {
        let frame = CGRect(x: 100, y: 200, width: 440, height: 480)

        let resized = FloatingPanelController.frame(keepingTopLeftOf: frame, size: CGSize(width: 440, height: 200))

        XCTAssertEqual(resized.minX, 100)
        XCTAssertEqual(resized.maxY, frame.maxY)
        XCTAssertEqual(resized.height, 200)
    }

    func testDefaultFrameSitsInTheTopRightCornerOfTheVisibleScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let size = CGSize(width: 440, height: 480)

        let frame = FloatingPanelController.defaultFrame(size: size, in: visible)

        XCTAssertEqual(frame.maxX, visible.maxX - FloatingPanelController.screenMargin)
        XCTAssertEqual(frame.maxY, visible.maxY - FloatingPanelController.screenMargin)
        XCTAssertEqual(frame.size, size)
    }
}
