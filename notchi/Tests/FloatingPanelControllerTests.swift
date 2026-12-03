import AppKit
import XCTest
@testable import notchi

@MainActor
final class FloatingPanelControllerTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    // The notch manager of each test posts here, so nothing reaches or comes from the app's own panels.
    private var notificationCenter: NotificationCenter!
    private var controllers: [FloatingPanelController] = []
    private var isMouseButtonDown = false
    private var cursor = CGPoint(x: -1000, y: -1000)
    // Where the content would report its lock button, in its own coordinates.
    private let lockButtonFrame = CGRect(x: 19, y: 6, width: 32, height: 32)
    // One made-up screen with a menu bar, so snapping never depends on the Mac running the tests.
    private let screen = (
        frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
        visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 970)
    )

    override func setUp() {
        super.setUp()
        suiteName = "FloatingPanelControllerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        notificationCenter = NotificationCenter()
    }

    override func tearDown() {
        for controller in controllers {
            controller.hide()
            // The content holds its controller, so a panel left with it would stay alive, and live, for the whole run.
            controller.panel?.contentView = nil
        }
        controllers = []
        defaults.removePersistentDomain(forName: suiteName)
        defaults.removePersistentDomain(forName: "\(suiteName!)-natural")
        defaults = nil
        notificationCenter = nil
        super.tearDown()
    }

    func testStartsUnlockedAndFullyOpaque() {
        let controller = makeController()

        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.isSuspended)
        XCTAssertFalse(controller.isLocked)
        XCTAssertEqual(controller.opacity, 1)
    }

    func testLockAndOpacitySurviveARelaunch() {
        let controller = makeController()
        controller.setLocked(true)
        controller.setOpacity(0.7)

        let relaunched = makeController()

        XCTAssertTrue(relaunched.isLocked)
        XCTAssertEqual(relaunched.opacity, 0.7)
    }

    func testOpacityNeverDropsBelowTheMinimumOrAboveOne() {
        let controller = makeController()

        controller.setOpacity(0.05)
        XCTAssertEqual(controller.opacity, FloatingPanelController.minimumOpacity)

        controller.setOpacity(4)
        XCTAssertEqual(controller.opacity, 1)
    }

    func testRestoreDoesNothingWhenThePanelWasHiddenAtQuit() {
        let controller = makeController()

        controller.restoreIfNeeded()

        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(controller.panel)
    }

    func testRestoreWaitsForLaunchPreparationToFinish() {
        defaults.set(true, forKey: AppSettings.floatingPanelVisibleKey)
        let controller = makeController()

        controller.restoreAfterLaunchPreparation()

        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(controller.panel)

        notificationCenter.post(name: .notchiLaunchHookInstallDidFinish, object: nil)

        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.panel?.isVisible, true)
    }

    func testRestoreOnlyEverReopensThePanelOnce() {
        defaults.set(true, forKey: AppSettings.floatingPanelVisibleKey)
        let controller = makeController()
        controller.restoreAfterLaunchPreparation()
        notificationCenter.post(name: .notchiLaunchHookInstallDidFinish, object: nil)
        controller.hide()
        // Whatever is saved, a panel the person closed is not brought back by a second restore.
        defaults.set(true, forKey: AppSettings.floatingPanelVisibleKey)

        notificationCenter.post(name: .notchiLaunchHookInstallDidFinish, object: nil)
        controller.restoreIfNeeded()

        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.panel?.isVisible, false)
    }

    func testRestoringWhileTheNotchIsOpenWaitsForItToClose() throws {
        defaults.set(true, forKey: AppSettings.floatingPanelVisibleKey)
        let controller = makeController()
        let notch = makeNotchManager()
        controller.restoreAfterLaunchPreparation()
        notch.expand()

        notificationCenter.post(name: .notchiLaunchHookInstallDidFinish, object: nil)

        let panel = try XCTUnwrap(controller.panel)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.isSuspended)
        XCTAssertFalse(panel.isVisible)

        notch.collapse()

        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(controller.isSuspended)
    }

    func testShowingAppliesTheLockAndOpacityAndRemembersItWasOpen() throws {
        let controller = makeController()
        controller.setLocked(true)
        controller.setOpacity(0.5)

        controller.show()
        let panel = try XCTUnwrap(controller.panel)

        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isMovable)
        XCTAssertFalse(panel.isMovableByWindowBackground)
        XCTAssertEqual(panel.alphaValue, 0.5, accuracy: 0.001)
        XCTAssertTrue(defaults.bool(forKey: AppSettings.floatingPanelVisibleKey))
    }

    func testHidingForgetsItWasOpen() {
        let controller = makeController()
        controller.show()

        controller.hide()

        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(controller.panel?.isVisible, false)
        XCTAssertFalse(defaults.bool(forKey: AppSettings.floatingPanelVisibleKey))
    }

    func testDefaultFrameSitsInTheTopRightCornerOfTheVisibleScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let size = CGSize(width: 440, height: 480)

        let frame = FloatingPanelController.defaultFrame(size: size, in: visible)

        XCTAssertEqual(frame.maxX, visible.maxX - FloatingPanelController.screenMargin)
        XCTAssertEqual(frame.maxY, visible.maxY - FloatingPanelController.screenMargin)
        XCTAssertEqual(frame.size, size)
    }

    func testOpensAlreadyFittedToItsContent() throws {
        let controller = makeController()

        controller.show()
        let panel = try XCTUnwrap(controller.panel)

        // The same content as the opened notch with this window's own insets and its taller island,
        // so the first layout has nothing left to resize. The island follows the app's own setting.
        let scale = NotchPanelManager.shared.panelScale
        let showsIsland = UserDefaults.standard.object(forKey: AppSettings.showGrassIslandKey) as? Bool ?? true
        XCTAssertEqual(
            panel.frame.width,
            NotchConstants.expandedPanelContentWidth * scale + FloatingPanelContentView.horizontalInset * 2,
            accuracy: 0.5
        )
        XCTAssertEqual(
            panel.frame.height,
            FloatingPanelContentView.contentHeight(
                mode: NotchContentView.panelMode(showGrassIsland: showsIsland, isActivityCollapsed: false),
                headerHeight: FloatingPanelContentView.fallbackHeaderHeight,
                panelScale: scale
            ),
            accuracy: 0.5
        )
    }

    func testZoomStartsAtTheNaturalSizeAndSurvivesARelaunch() {
        let controller = makeController()
        XCTAssertEqual(controller.zoom, 1)

        controller.setZoom(1.2)

        XCTAssertEqual(makeController().zoom, 1.2)
    }

    func testZoomStaysWithinItsRange() {
        let controller = makeController()

        controller.setZoom(0.1)
        XCTAssertEqual(controller.zoom, FloatingPanelController.zoomRange.lowerBound)

        controller.setZoom(9)
        XCTAssertEqual(controller.zoom, FloatingPanelController.zoomRange.upperBound)
    }

    func testZoomingAPanelAwayFromTheEdgesResizesItAroundItsTopLeftCorner() throws {
        let controller = makeController()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        panel.setFrameOrigin(CGPoint(x: 500, y: 300))
        let natural = panel.frame
        XCTAssertEqual(controller.anchor, .topLeft)

        controller.setZoom(1.25)

        XCTAssertEqual(panel.frame.minX, natural.minX)
        XCTAssertEqual(panel.frame.maxY, natural.maxY)
        XCTAssertEqual(panel.frame.size, FloatingPanelController.panelSize(naturalSize: natural.size, zoom: 1.25))

        controller.setZoom(0.8)

        XCTAssertEqual(panel.frame.minX, natural.minX)
        XCTAssertEqual(panel.frame.maxY, natural.maxY)
        XCTAssertEqual(panel.frame.size, FloatingPanelController.panelSize(naturalSize: natural.size, zoom: 0.8))
    }

    func testDraggingTheGripZoomsThePanel() throws {
        let controller = makeController()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        let natural = panel.frame.size

        // A tenth of the panel's size, along its diagonal.
        controller.resize(from: 1, draggedBy: CGSize(width: natural.width * 0.1, height: natural.height * 0.1))

        XCTAssertEqual(controller.zoom, 1.1, accuracy: 0.0001)
        XCTAssertEqual(panel.frame.size, FloatingPanelController.panelSize(naturalSize: natural, zoom: controller.zoom))
    }

    func testAZoomedPanelReopensAtItsZoomedSize() throws {
        let natural = try naturalPanelSize()
        makeController().setZoom(1.3)

        let relaunched = makeController()
        relaunched.show()

        XCTAssertEqual(
            relaunched.panel?.frame.size,
            FloatingPanelController.panelSize(naturalSize: natural, zoom: 1.3)
        )
    }

    func testDroppingThePanelNearACornerSettlesItThere() throws {
        let controller = makeController()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        let visible = screen.visibleFrame
        let margin = FloatingPanelController.screenMargin

        panel.setFrameOrigin(CGPoint(x: visible.maxX - panel.frame.width - 5, y: visible.minY + 20))

        XCTAssertEqual(panel.frame.maxX, visible.maxX - margin)
        XCTAssertEqual(panel.frame.minY, visible.minY + margin)
    }

    func testDroppingThePanelAwayFromTheEdgesLeavesItThere() throws {
        let controller = makeController()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        let dropped = CGPoint(x: 500, y: 300)

        panel.setFrameOrigin(dropped)

        XCTAssertEqual(panel.frame.origin, dropped)
    }

    func testThePanelOnlySnapsOnceTheDragIsOver() async throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        let nearTheLeftEdge = CGPoint(x: screen.visibleFrame.minX + 3, y: 300)

        isMouseButtonDown = true
        panel.setFrameOrigin(nearTheLeftEdge)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(panel.frame.origin, nearTheLeftEdge, "still being dragged")

        isMouseButtonDown = false
        await waitUntil { panel.frame.origin != nearTheLeftEdge }

        XCTAssertEqual(panel.frame.minX, screen.visibleFrame.minX + FloatingPanelController.screenMargin)
        XCTAssertEqual(panel.frame.minY, 300)
    }

    // The bottom edge, because AppKit itself keeps a window from going under the real menu bar at the top.
    func testTheSnapSettlesWithAnAnimation() async throws {
        let controller = makeController(animationDuration: 0.05)
        let panel = try showWithoutContent(controller)
        let target = screen.visibleFrame.minY + FloatingPanelController.screenMargin

        panel.setFrameOrigin(CGPoint(x: 500, y: screen.visibleFrame.minY + 2))
        await waitUntil { panel.frame.minY == target }
        // Long enough for the settle to finish, and to show it does not start over.
        try await Task.sleep(for: .milliseconds(120))

        XCTAssertEqual(panel.frame.minY, target)
        XCTAssertEqual(panel.frame.minX, 500)
    }

    func testALockedPanelDoesNotSnap() throws {
        let controller = makeController()
        controller.setLocked(true)
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        let nearTheCorner = CGPoint(x: screen.visibleFrame.minX + 3, y: screen.visibleFrame.minY + 3)

        panel.setFrameOrigin(nearTheCorner)

        XCTAssertEqual(panel.frame.origin, nearTheCorner)
    }

    func testResizingNextToAnEdgeDoesNotSnap() throws {
        let controller = makeController()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        // Far enough from the bottom at 100% that growing the panel is what brings its edge close.
        let bottomGap = FloatingPanelController.snapDistance + panel.frame.height * 0.2
        panel.setFrameOrigin(CGPoint(x: 500, y: screen.visibleFrame.minY + bottomGap))
        let topLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)

        controller.setZoom(1.2)

        XCTAssertLessThan(panel.frame.minY - screen.visibleFrame.minY, FloatingPanelController.snapDistance)
        XCTAssertEqual(CGPoint(x: panel.frame.minX, y: panel.frame.maxY), topLeft)
    }

    func testThePanelOnlyLetsClicksThroughWhenLockedAndSeeThrough() {
        let controller = makeController()
        XCTAssertFalse(controller.isClickThrough)

        controller.setLocked(true)
        XCTAssertFalse(controller.isClickThrough, "locked at full opacity still takes clicks")

        controller.setOpacity(0.7)
        XCTAssertTrue(controller.isClickThrough)

        controller.setLocked(false)
        XCTAssertFalse(controller.isClickThrough, "see-through but unlocked still takes clicks")
    }

    func testAClickThroughPanelIgnoresTheMouseEverywhereButOverTheLockButton() throws {
        let controller = makeController()
        let panel = try showClickThrough(controller)

        moveCursor(toContentPoint: CGPoint(x: 200, y: 200), of: panel, in: controller)
        XCTAssertTrue(panel.ignoresMouseEvents)

        moveCursor(toContentPoint: CGPoint(x: lockButtonFrame.midX, y: lockButtonFrame.midY), of: panel, in: controller)
        XCTAssertFalse(panel.ignoresMouseEvents)

        moveCursor(toContentPoint: CGPoint(x: lockButtonFrame.maxX + 20, y: lockButtonFrame.midY), of: panel, in: controller)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testUnlockingOrFullOpacityGivesThePanelItsClicksBack() throws {
        let controller = makeController()
        let panel = try showClickThrough(controller)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(controller.isTrackingCursor)

        controller.setLocked(false)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(controller.isTrackingCursor)

        controller.setLocked(true)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(controller.isTrackingCursor)

        controller.setOpacity(1)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(controller.isTrackingCursor)
    }

    func testAClickThroughPanelReportsWhereTheCursorIsOverItsContent() throws {
        let controller = makeController()
        controller.setZoom(1.25)
        let panel = try showClickThrough(controller)

        moveCursor(toContentPoint: CGPoint(x: 120, y: 80), of: panel, in: controller)
        let reported = try XCTUnwrap(controller.clickThroughCursor)
        XCTAssertEqual(reported.x, 120, accuracy: 0.001)
        XCTAssertEqual(reported.y, 80, accuracy: 0.001)

        cursor = CGPoint(x: panel.frame.maxX + 50, y: panel.frame.midY)
        controller.cursorDidMove()
        XCTAssertNil(controller.clickThroughCursor)
    }

    func testAPanelThatTakesClicksReportsNoCursor() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)

        moveCursor(toContentPoint: CGPoint(x: 120, y: 80), of: panel, in: controller)

        XCTAssertNil(controller.clickThroughCursor)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(controller.isTrackingCursor)
    }

    func testAClickThroughPanelKeepsAnsweringUntilItKnowsWhereItsLockButtonIs() throws {
        let controller = makeController()
        controller.setLocked(true)
        controller.setOpacity(0.5)
        let panel = try showWithoutContent(controller)

        XCTAssertTrue(controller.isClickThrough)
        XCTAssertFalse(panel.ignoresMouseEvents)

        controller.lockButtonFrameDidChange(lockButtonFrame)

        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testClickThroughSurvivesARelaunch() throws {
        let controller = makeController()
        controller.setLocked(true)
        controller.setOpacity(0.5)

        let relaunched = makeController()
        let panel = try showWithoutContent(relaunched)
        relaunched.lockButtonFrameDidChange(lockButtonFrame)

        XCTAssertTrue(relaunched.isClickThrough)
        XCTAssertTrue(relaunched.isTrackingCursor)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testTheCursorIsNotFollowedWhileThePanelIsOutOfTheWayOfTheNotch() throws {
        let controller = makeController()
        let notch = makeNotchManager()
        let panel = try showClickThrough(controller)
        moveCursor(toContentPoint: CGPoint(x: 120, y: 80), of: panel, in: controller)
        XCTAssertNotNil(controller.clickThroughCursor)

        notch.expand()
        XCTAssertFalse(controller.isTrackingCursor)
        XCTAssertNil(controller.clickThroughCursor)

        notch.collapse()
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(controller.isTrackingCursor)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertNotNil(controller.clickThroughCursor)
    }

    func testClosingAClickThroughPanelStopsFollowingTheCursor() throws {
        let controller = makeController()
        let panel = try showClickThrough(controller)

        controller.hide()

        XCTAssertFalse(controller.isTrackingCursor)
        XCTAssertFalse(panel.ignoresMouseEvents)
    }

    func testAPanelOpeningForTheFirstTimeHoldsOnToTheRightEdgeItStartsAgainst() {
        let controller = makeController()

        controller.show()

        XCTAssertEqual(controller.anchor, .topRight)
    }

    func testAPanelDroppedInTheBottomRightCornerGrowsUpAndToTheLeft() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        let natural = panel.frame.size
        dropInBottomRightCorner(panel)
        let corner = CGPoint(x: panel.frame.maxX, y: panel.frame.minY)

        XCTAssertEqual(controller.anchor, .bottomRight)

        controller.setZoom(1.25)
        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
        XCTAssertEqual(panel.frame.size, FloatingPanelController.panelSize(naturalSize: natural, zoom: 1.25))

        controller.setZoom(0.8)
        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
        XCTAssertEqual(panel.frame.size, FloatingPanelController.panelSize(naturalSize: natural, zoom: 0.8))
    }

    func testCollapsingToTheIslandKeepsThePanelInItsBottomRightCorner() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        let natural = panel.frame.size
        dropInBottomRightCorner(panel)
        let corner = CGPoint(x: panel.frame.maxX, y: panel.frame.minY)

        controller.contentSizeDidChange(CGSize(width: natural.width, height: 167))
        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
        XCTAssertEqual(panel.frame.height, 167)

        controller.contentSizeDidChange(natural)
        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
        XCTAssertEqual(panel.frame.size, natural)
    }

    func testPullingTheGripOutwardsGrowsAPanelHeldInTheBottomRightCorner() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        let natural = panel.frame.size
        dropInBottomRightCorner(panel)
        let corner = CGPoint(x: panel.frame.maxX, y: panel.frame.minY)

        // The grip is in the top-left corner now; this is a tenth of the panel's size up and to the left.
        controller.resize(from: 1, draggedBy: CGSize(width: natural.width * 0.1, height: natural.height * 0.1))

        XCTAssertEqual(controller.zoom, 1.1, accuracy: 0.0001)
        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
    }

    func testAPanelSnappedToTheRightEdgeKeepsThatEdgeAndItsTop() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        panel.setFrameOrigin(CGPoint(x: screen.visibleFrame.maxX - panel.frame.width - 5, y: 300))
        let topRight = CGPoint(x: panel.frame.maxX, y: panel.frame.maxY)

        XCTAssertEqual(controller.anchor, .topRight)

        controller.setZoom(1.2)

        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.maxY), topRight)
    }

    func testAPanelSnappedToTheBottomEdgeKeepsThatEdgeAndItsLeft() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        panel.setFrameOrigin(CGPoint(x: 500, y: screen.visibleFrame.minY + 5))
        let bottomLeft = panel.frame.origin

        XCTAssertEqual(controller.anchor, .bottomLeft)

        controller.setZoom(1.2)

        XCTAssertEqual(panel.frame.origin, bottomLeft)
    }

    func testDraggingThePanelAwayFromTheEdgesGivesItsTopLeftAnchorBack() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        dropInBottomRightCorner(panel)
        XCTAssertEqual(controller.anchor, .bottomRight)

        panel.setFrameOrigin(CGPoint(x: 500, y: 300))
        let topLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)

        XCTAssertEqual(controller.anchor, .topLeft)

        controller.setZoom(1.2)

        XCTAssertEqual(CGPoint(x: panel.frame.minX, y: panel.frame.maxY), topLeft)
    }

    func testTheAnchorSurvivesARelaunchAndTheNotchSwap() throws {
        let controller = makeController()
        let notch = makeNotchManager()
        let panel = try showWithoutContent(controller)
        dropInBottomRightCorner(panel)
        let frame = panel.frame

        notch.expand()
        notch.collapse()

        XCTAssertEqual(controller.anchor, .bottomRight)
        XCTAssertEqual(panel.frame, frame)
        XCTAssertEqual(makeController().anchor, .bottomRight)
    }

    func testALockedPanelKeepsItsAnchor() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        dropInBottomRightCorner(panel)
        let corner = CGPoint(x: panel.frame.maxX, y: panel.frame.minY)
        controller.setLocked(true)

        controller.contentSizeDidChange(CGSize(width: panel.frame.width, height: 167))

        XCTAssertEqual(controller.anchor, .bottomRight)
        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
    }

    func testAnAnchoredResizeIsNotTakenForThePanelBeingDropped() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        dropInBottomRightCorner(panel)
        let corner = CGPoint(x: panel.frame.maxX, y: panel.frame.minY)

        // Wide enough to bring the left edge within reach of the screen's left edge, which would pull a dropped panel in.
        let width = panel.frame.maxX - screen.visibleFrame.minX - 18
        controller.contentSizeDidChange(CGSize(width: width, height: panel.frame.height))

        XCTAssertEqual(panel.frame.width, width)
        XCTAssertEqual(CGPoint(x: panel.frame.maxX, y: panel.frame.minY), corner)
        XCTAssertEqual(controller.anchor, .bottomRight)
    }

    func testAPanelThatGrowsPastTheScreenIsBroughtBackOntoIt() throws {
        let controller = makeController()
        let panel = try showWithoutContent(controller)
        panel.setFrameOrigin(CGPoint(x: 500, y: screen.visibleFrame.minY + 60))
        XCTAssertEqual(controller.anchor, .topLeft)

        controller.setZoom(1.4)

        XCTAssertEqual(panel.frame.minY, screen.visibleFrame.minY)
        XCTAssertEqual(panel.frame.minX, 500)
    }

    func testOpeningTheNotchMovesThePanelOutOfTheWay() throws {
        let controller = makeController()
        let notch = makeNotchManager()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)

        notch.expand()

        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(controller.isSuspended)
        XCTAssertTrue(controller.isVisible)
    }

    func testClosingTheNotchBringsThePanelBackWhereItWas() throws {
        let controller = makeController()
        let notch = makeNotchManager()
        controller.setOpacity(0.7)
        controller.setZoom(1.2)
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        panel.setFrameOrigin(CGPoint(x: panel.frame.minX - 120, y: panel.frame.minY - 80))
        let frame = panel.frame

        notch.expand()
        notch.collapse()

        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(controller.isSuspended)
        XCTAssertEqual(panel.frame, frame)
        XCTAssertEqual(panel.alphaValue, 0.7, accuracy: 0.001)
    }

    func testClosingTheNotchLeavesAPanelThePersonClosedAlone() throws {
        let controller = makeController()
        let notch = makeNotchManager()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        controller.hide()

        notch.expand()
        notch.collapse()

        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.isSuspended)
    }

    func testClosingThePanelWhileTheNotchIsOpenKeepsItClosed() throws {
        let controller = makeController()
        let notch = makeNotchManager()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        notch.expand()

        controller.hide()
        notch.collapse()

        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(defaults.bool(forKey: AppSettings.floatingPanelVisibleKey))
    }

    func testSteppingAsideDoesNotForgetThePanelWasOpen() {
        let controller = makeController()
        let notch = makeNotchManager()
        controller.show()

        notch.expand()

        XCTAssertTrue(defaults.bool(forKey: AppSettings.floatingPanelVisibleKey))

        // Quitting with the notch open: the next launch still reopens the panel.
        let relaunched = makeController()
        relaunched.restoreIfNeeded()

        XCTAssertTrue(relaunched.isVisible)
        XCTAssertEqual(relaunched.panel?.isVisible, true)
    }

    func testPoppingOutOfTheOpenNotchEndsWithThePanelShowing() throws {
        let controller = makeController()
        let notch = makeNotchManager()
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        notch.expand()
        XCTAssertFalse(panel.isVisible, "precondition: the open notch has the panel out of the way")

        // What the notch's "Float panel" button does.
        controller.show()
        notch.collapse()

        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(controller.isSuspended)
        XCTAssertEqual(panel.alphaValue, controller.opacity, accuracy: 0.001)
    }

    func testTheNotchDoesNotOpenAPanelNobodyAskedFor() {
        let controller = makeController()
        let notch = makeNotchManager()

        notch.expand()
        notch.collapse()

        XCTAssertFalse(controller.isVisible)
        XCTAssertFalse(controller.isSuspended)
        XCTAssertNil(controller.panel)
    }

    func testTheFadeEndsWithThePanelOutAndThenBackAtItsOpacity() async throws {
        let controller = makeController(animationDuration: 0.05)
        let notch = makeNotchManager()
        controller.setOpacity(0.5)
        let panel = try showWithoutContent(controller)

        notch.expand()
        await waitUntil { !panel.isVisible }

        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 0.5, accuracy: 0.001, "a hidden panel is never left transparent")

        notch.collapse()
        XCTAssertTrue(panel.isVisible)
        await waitUntil { abs(panel.alphaValue - 0.5) < 0.001 }

        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 0.5, accuracy: 0.001)
    }

    func testClosingTheNotchMidFadeKeepsThePanelOnScreen() async throws {
        let controller = makeController(animationDuration: 0.3)
        let notch = makeNotchManager()
        let panel = try showWithoutContent(controller)

        notch.expand()
        await waitUntil { panel.alphaValue < 0.9 }
        notch.collapse()
        await waitUntil { abs(panel.alphaValue - 1) < 0.001 }
        // Long enough for both fades' completions to have run.
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(controller.isSuspended)
        XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.001)
    }

    func testPoppingOutMidFadeKeepsThePanelOnScreen() async throws {
        let controller = makeController(animationDuration: 0.3)
        let notch = makeNotchManager()
        let panel = try showWithoutContent(controller)

        notch.expand()
        await waitUntil { panel.alphaValue < 0.9 }
        controller.show()
        notch.collapse()
        // Past the end of the fade-out that was cut short, whose completion must not take the panel away.
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.001)
    }

    private func makeController(animationDuration: TimeInterval = 0) -> FloatingPanelController {
        let controller = FloatingPanelController(
            defaults: defaults,
            frameAutosaveName: nil,
            notificationCenter: notificationCenter,
            animationDuration: animationDuration,
            isMouseButtonDown: { [unowned self] in self.isMouseButtonDown },
            screens: { [unowned self] in [self.screen] },
            mouseLocation: { [unowned self] in self.cursor },
            monitorsCursor: false
        )
        controllers.append(controller)
        return controller
    }

    /// Close enough to the corner of the made-up screen for the drop to snap into it.
    private func dropInBottomRightCorner(_ panel: NSPanel) {
        panel.setFrameOrigin(CGPoint(
            x: screen.visibleFrame.maxX - panel.frame.width - 5,
            y: screen.visibleFrame.minY + 5
        ))
    }

    /// Locked at 70%, with the lock button where the content would report it.
    private func showClickThrough(_ controller: FloatingPanelController) throws -> NSPanel {
        controller.setLocked(true)
        controller.setOpacity(0.7)
        let panel = try showWithoutContent(controller)
        controller.lockButtonFrameDidChange(lockButtonFrame)
        return panel
    }

    private func moveCursor(toContentPoint point: CGPoint, of panel: NSPanel, in controller: FloatingPanelController) {
        cursor = CGPoint(
            x: panel.frame.minX + point.x * controller.zoom,
            y: panel.frame.maxY - point.y * controller.zoom
        )
        controller.cursorDidMove()
    }

    private func naturalPanelSize() throws -> CGSize {
        let controller = FloatingPanelController(
            defaults: try XCTUnwrap(UserDefaults(suiteName: "\(suiteName!)-natural")),
            frameAutosaveName: nil,
            notificationCenter: notificationCenter,
            animationDuration: 0
        )
        controllers.append(controller)
        controller.show()
        return try XCTUnwrap(controller.panel).frame.size
    }

    /// The fade tests let the run loop turn, and the real content would then run its onAppear work,
    /// a shell probe for installed hooks, inside the test host.
    private func showWithoutContent(_ controller: FloatingPanelController) throws -> NSPanel {
        controller.show()
        let panel = try XCTUnwrap(controller.panel)
        panel.contentView = NSView()
        return panel
    }

    private func makeNotchManager() -> NotchPanelManager {
        NotchPanelManager(
            notificationCenter: notificationCenter,
            userDefaults: defaults,
            activeSessionCountProvider: { 0 },
            collapsedRingVisibleProvider: { false },
            mouseLocationProvider: { .zero },
            isTextEditingActive: { false },
            collapsedHoverEnterFeedback: {},
            pinToggleFeedback: {},
            startEventMonitors: false,
            observeExternalState: false
        )
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
