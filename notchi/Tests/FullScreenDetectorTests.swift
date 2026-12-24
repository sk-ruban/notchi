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

    private let gameProcessID: pid_t = 100
    private let otherProcessID: pid_t = 200
    private let builtInBounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let externalBounds = CGRect(x: 1728, y: 0, width: 2560, height: 1440)

    private func window(_ processID: pid_t, _ bounds: CGRect) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: processID,
            kCGWindowBounds as String: bounds.dictionaryRepresentation as NSDictionary,
        ]
    }

    private func gameDisplayIndex(_ windows: [[String: Any]]) -> Int? {
        FullScreenDetector.displayIndex(
            ofApp: gameProcessID,
            windows: windows,
            displayBounds: [builtInBounds, externalBounds]
        )
    }

    func testGameOnExternalDisplayIsNotAttributedToBuiltInDisplay() {
        let windows = [window(otherProcessID, builtInBounds), window(gameProcessID, externalBounds)]

        XCTAssertEqual(gameDisplayIndex(windows), 1)
    }

    func testLargestWindowDecidesTheDisplay() {
        let smallWindow = CGRect(x: 100, y: 100, width: 300, height: 200)
        let windows = [window(gameProcessID, smallWindow), window(gameProcessID, externalBounds)]

        XCTAssertEqual(gameDisplayIndex(windows), 1)
    }

    func testWindowStillGrowingToFullSizeIsAttributedToItsDisplay() {
        let windows = [window(gameProcessID, externalBounds.insetBy(dx: 40, dy: 40))]

        XCTAssertEqual(gameDisplayIndex(windows), 1)
    }

    func testAppWithoutWindowsHasNoDisplay() {
        XCTAssertNil(gameDisplayIndex([window(otherProcessID, builtInBounds)]))
    }
}
