import AppKit
import XCTest
@testable import notchi

@MainActor
final class HapticServiceTests: XCTestCase {
    private typealias Pattern = NSHapticFeedbackManager.FeedbackPattern

    func testHapticFeedbackIsOnByDefault() throws {
        let suiteName = "HapticServiceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AppSettings.registerDefaults(in: defaults)

        XCTAssertTrue(defaults.bool(forKey: AppSettings.isHapticFeedbackEnabledKey))
    }

    func testEachHapticPlaysItsPatternWhenEnabled() {
        let expected: [Pattern] = [.levelChange, .alignment, .alignment, .generic, .alignment, .alignment]
        var played: [Pattern] = []
        let haptics = HapticService(isEnabled: { true }, performPattern: { played.append($0) })

        playEveryHaptic(on: haptics)

        XCTAssertEqual(played, expected)
    }

    func testNoHapticPlaysWhenDisabled() {
        var played: [Pattern] = []
        let haptics = HapticService(isEnabled: { false }, performPattern: { played.append($0) })

        playEveryHaptic(on: haptics)

        XCTAssertEqual(played, [])
    }

    func testTurningTheSettingOffStopsHapticsOnAnExistingService() {
        let expected: [Pattern] = [.levelChange]
        var isEnabled = true
        var played: [Pattern] = []
        let haptics = HapticService(isEnabled: { isEnabled }, performPattern: { played.append($0) })

        haptics.playToggle()
        isEnabled = false
        haptics.playToggle()

        XCTAssertEqual(played, expected)
    }

    func testHoverClicksInQuickSuccessionPlayOnce() {
        let expected: [Pattern] = [.alignment]
        var played: [Pattern] = []
        let haptics = HapticService(isEnabled: { true }, performPattern: { played.append($0) })

        haptics.playHoverClick()
        haptics.playHoverClick()

        XCTAssertEqual(played, expected)
    }

    private func playEveryHaptic(on haptics: HapticService) {
        haptics.playToggle()
        haptics.playSessionSelection()
        haptics.playNavigationTap()
        haptics.playButtonPress()
        haptics.playChartSelection()
        haptics.playHoverClick()
    }
}
