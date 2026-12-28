import XCTest
@testable import notchi

final class GhosttyTabFocuserTests: XCTestCase {
    private typealias Process = GhosttyTabFocuser.RunningProcess

    private static let ghostty: pid_t = 10
    private static let firstTTY: dev_t = 1
    private static let secondTTY: dev_t = 2
    private static let nestedTTY: dev_t = 3

    // Two tabs, each a login shell running an agent.
    private static let firstAgent: pid_t = 22
    private static let secondAgent: pid_t = 32
    private static let firstTab: [pid_t: Process] = [
        20: Process(parentProcessId: ghostty, ttyDevice: firstTTY),
        21: Process(parentProcessId: 20, ttyDevice: firstTTY),
        firstAgent: Process(parentProcessId: 21, ttyDevice: firstTTY),
    ]
    private static let secondTab: [pid_t: Process] = [
        30: Process(parentProcessId: ghostty, ttyDevice: secondTTY),
        31: Process(parentProcessId: 30, ttyDevice: secondTTY),
        secondAgent: Process(parentProcessId: 31, ttyDevice: secondTTY),
    ]
    private static let twoTabs = firstTab.merging(secondTab) { first, _ in first }

    func testAgentInTheSecondOfTwoTabsIsMatchedToThatTabsTTY() {
        XCTAssertEqual(
            GhosttyTabFocuser.ttyToFocus(for: Self.secondAgent, in: Self.ghostty, processes: Self.twoTabs),
            Self.secondTTY
        )
    }

    func testASingleTabNeedsNoFocusing() {
        XCTAssertNil(GhosttyTabFocuser.ttyToFocus(for: Self.firstAgent, in: Self.ghostty, processes: Self.firstTab))
    }

    func testTabsOfAnotherTerminalAreNotCounted() {
        var processes = Self.firstTab
        processes[40] = Process(parentProcessId: 11, ttyDevice: Self.secondTTY)

        XCTAssertNil(GhosttyTabFocuser.ttyToFocus(for: Self.firstAgent, in: Self.ghostty, processes: processes))
    }

    func testHelperProcessesWithoutATTYAreNotCountedAsTabs() {
        var processes = Self.firstTab
        processes[40] = Process(parentProcessId: Self.ghostty, ttyDevice: nil)

        XCTAssertNil(GhosttyTabFocuser.ttyToFocus(for: Self.firstAgent, in: Self.ghostty, processes: processes))
    }

    func testAgentOnANestedTTYIsMatchedToTheTabsOwnTTY() {
        var processes = Self.twoTabs
        processes[Self.secondAgent] = Process(parentProcessId: 31, ttyDevice: Self.nestedTTY)

        XCTAssertEqual(
            GhosttyTabFocuser.ttyToFocus(for: Self.secondAgent, in: Self.ghostty, processes: processes),
            Self.secondTTY
        )
    }

    func testAgentOutsideGhosttyMatchesNoTab() {
        var processes = Self.twoTabs
        processes[50] = Process(parentProcessId: 1, ttyDevice: Self.nestedTTY)

        XCTAssertNil(GhosttyTabFocuser.ttyToFocus(for: 50, in: Self.ghostty, processes: processes))
    }

    func testAncestryCycleMatchesNoTab() {
        var processes = Self.twoTabs
        processes[50] = Process(parentProcessId: 51, ttyDevice: Self.nestedTTY)
        processes[51] = Process(parentProcessId: 50, ttyDevice: Self.nestedTTY)

        XCTAssertNil(GhosttyTabFocuser.ttyToFocus(for: 50, in: Self.ghostty, processes: processes))
    }

    func testGhosttyWithATTYPropertyIsSupported() throws {
        let bundleURL = try makeGhosttyBundle(definition: #"<property name="tty" code="Gtty" type="text"/>"#)

        XCTAssertTrue(GhosttyTabFocuser.exposesTTY(bundleURL: bundleURL))
    }

    func testGhosttyBeforeTheTTYPropertyIsNotSupported() throws {
        let bundleURL = try makeGhosttyBundle(definition: #"<property name="working directory" code="Gwdr" type="text"/>"#)

        XCTAssertFalse(GhosttyTabFocuser.exposesTTY(bundleURL: bundleURL))
    }

    func testGhosttyWithoutScriptingIsNotSupported() {
        let bundleURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")

        XCTAssertFalse(GhosttyTabFocuser.exposesTTY(bundleURL: bundleURL))
    }

    private func makeGhosttyBundle(definition: String) throws -> URL {
        let bundleURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).app")
        let resourcesURL = bundleURL.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: bundleURL) }
        try Data(definition.utf8).write(to: resourcesURL.appendingPathComponent("Ghostty.sdef"))
        return bundleURL
    }
}
