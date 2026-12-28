import XCTest
@testable import notchi

@MainActor
final class TerminalQuietSettingTests: XCTestCase {
    func testQuietWhenTerminalFocusedIsOnByDefault() throws {
        let suiteName = "TerminalQuietSettingTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppSettings.registerDefaults(in: defaults)

        XCTAssertTrue(defaults.bool(forKey: AppSettings.quietWhenTerminalFocusedKey))
    }

    func testSoundIsSilencedOnlyWhenTheSettingIsOnAndATerminalIsInFront() {
        XCTAssertTrue(SoundService.isSilencedByTerminal(quietWhenTerminalFocused: true, isTerminalFocused: { true }))
        XCTAssertFalse(SoundService.isSilencedByTerminal(quietWhenTerminalFocused: true, isTerminalFocused: { false }))
        XCTAssertFalse(SoundService.isSilencedByTerminal(quietWhenTerminalFocused: false, isTerminalFocused: { true }))
        XCTAssertFalse(SoundService.isSilencedByTerminal(quietWhenTerminalFocused: false, isTerminalFocused: { false }))
    }

    func testFrontmostAppIsNotCheckedWhenTheSettingIsOff() {
        var checked = false

        _ = SoundService.isSilencedByTerminal(quietWhenTerminalFocused: false, isTerminalFocused: {
            checked = true
            return true
        })

        XCTAssertFalse(checked)
    }
}
