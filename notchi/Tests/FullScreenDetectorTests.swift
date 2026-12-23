import AppKit
import XCTest
@testable import notchi

final class FullScreenDetectorTests: XCTestCase {
    private let builtInUUID = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
    private let externalUUID = "A1B2C3D4-0000-1111-2222-333344445555"
    private let desktopSpaceType = 0
    private let fullScreenSpaceType = 4

    private func display(_ identifier: String, spaceType: Int) -> [String: Any] {
        ["Display Identifier": identifier, "Current Space": ["type": spaceType]]
    }

    func testDisplayShowingFullScreenSpaceIsFullScreen() {
        let spaces = [display(builtInUUID, spaceType: fullScreenSpaceType)]

        XCTAssertTrue(FullScreenDetector.isFullScreenSpace(displayUUID: builtInUUID, managedDisplaySpaces: spaces))
    }

    func testFullScreenSpaceOnAnotherDisplayIsIgnored() {
        let spaces = [
            display(externalUUID, spaceType: fullScreenSpaceType),
            display(builtInUUID, spaceType: desktopSpaceType),
        ]

        XCTAssertFalse(FullScreenDetector.isFullScreenSpace(displayUUID: builtInUUID, managedDisplaySpaces: spaces))
    }

    func testSharedSpacesEntryAppliesToEveryDisplay() {
        let spaces = [display("Main", spaceType: fullScreenSpaceType)]

        XCTAssertTrue(FullScreenDetector.isFullScreenSpace(displayUUID: builtInUUID, managedDisplaySpaces: spaces))
    }

    func testMissingSpaceInformationIsNotFullScreen() {
        XCTAssertFalse(FullScreenDetector.isFullScreenSpace(displayUUID: builtInUUID, managedDisplaySpaces: []))
    }

    func testHiddenMenuBarCountsAsFullScreen() {
        XCTAssertTrue(FullScreenDetector.hidesMenuBar([.hideDock, .hideMenuBar]))
    }

    func testAutoHiddenMenuBarCountsAsFullScreen() {
        XCTAssertTrue(FullScreenDetector.hidesMenuBar([.autoHideDock, .autoHideMenuBar]))
    }

    func testHiddenDockAloneIsNotFullScreen() {
        XCTAssertFalse(FullScreenDetector.hidesMenuBar([.hideDock]))
    }
}
