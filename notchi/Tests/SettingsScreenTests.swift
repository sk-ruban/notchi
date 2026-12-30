import XCTest
@testable import notchi

final class SettingsScreenTests: XCTestCase {
    func testBackActionPopsWhenSubScreenIsPushed() {
        XCTAssertEqual(SettingsScreen.backAction(for: [.general]), .popScreen)
        XCTAssertEqual(SettingsScreen.backAction(for: [.emotionAnalysis]), .popScreen)
    }

    func testBackActionExitsSettingsWhenOnMainPage() {
        XCTAssertEqual(SettingsScreen.backAction(for: []), .exitSettings)
    }

    func testScreensWaitingForAPasteKeepTheirPlace() {
        for screen in [SettingsScreen.t3Remote, .devinCloud, .emotionAnalysis] {
            XCTAssertTrue(SettingsScreen.keepsPlace(for: [screen], isT3Paired: false, isDevinConnected: false), "\(screen)")
        }
    }

    func testConnectedScreensDoNotKeepTheirPlace() {
        for screen in [SettingsScreen.t3Remote, .devinCloud] {
            XCTAssertFalse(SettingsScreen.keepsPlace(for: [screen], isT3Paired: true, isDevinConnected: true), "\(screen)")
        }
    }

    func testScreensWithNothingToPasteDoNotKeepTheirPlace() {
        for path in [[], [SettingsScreen.general], [.appearance], [.claudeAccount(id: "work")]] {
            XCTAssertFalse(SettingsScreen.keepsPlace(for: path, isT3Paired: false, isDevinConnected: false), "\(path)")
        }
    }
}
