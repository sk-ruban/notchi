import AppKit
import XCTest
@testable import notchi

@MainActor
final class FloatingPanelTests: XCTestCase {
    func testStaysFixedOnScreenAcrossSpacesAndOverFullScreenApps() {
        let panel = FloatingPanel(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100))

        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.stationary))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.hidesOnDeactivate)
    }
}
