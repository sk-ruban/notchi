import XCTest
@testable import notchi

private enum Fixture {
    static let paneId = "block:01a2aaab-22ca-7dee-a34b-0585505f3399"
    static let sessionUUID = "01a2aaab-22c9-7484-a8eb-09f399224481"
    static let oneSession = #"{"sessions":[{"session_id":"session:01a2aaab-22c9-7484-a8eb-09f399224481","label":"a"}]}"#
    static let twoSessions = #"{"sessions":[{"session_id":"session:01a2aaab-22c9-7484-a8eb-09f399224481"},{"session_id":"session:02"}]}"#
    static let pane = #"{"session_id":"session:01a2aaab-22c9-7484-a8eb-09f399224481","block":{"block_id":"b"}}"#
    static let focusCommand = "block focus block:01a2aaab-22ca-7dee-a34b-0585505f3399"
    static let listCommand = "ls --json"
    static let inspectCommand = "block inspect block:01a2aaab-22ca-7dee-a34b-0585505f3399 --json"
}

@MainActor
final class RexPaneFocuserTests: XCTestCase {
    func testPaneIsFocusedFirst() {
        var commands: [String] = []

        _ = RexPaneFocuser.focusPane(Fixture.paneId) { arguments in
            commands.append(arguments.joined(separator: " "))
            return Data(Fixture.oneSession.utf8)
        }

        XCTAssertEqual(commands.first, Fixture.focusCommand)
    }

    func testTheOnlyRexSessionDoesNotNeedShowing() {
        XCTAssertNil(focusPane(sessions: Fixture.oneSession, pane: Fixture.pane))
    }

    func testThePanesSessionNeedsShowingWhenRexHasSeveral() {
        XCTAssertEqual(focusPane(sessions: Fixture.twoSessions, pane: Fixture.pane), Fixture.sessionUUID)
    }

    func testAClosedPaneHasNoSessionToShow() {
        XCTAssertNil(focusPane(sessions: Fixture.twoSessions, pane: ""))
    }

    func testASessionIdThatCouldAlterTheScriptIsRejected() {
        XCTAssertNil(focusPane(sessions: Fixture.twoSessions, pane: #"{"session_id":"session:a\") & quit"}"#))
    }

    func testSessionOutsideRexHasNoFocusAction() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(RexPaneFocuser.focusAction(for: session))
    }

    private func focusPane(sessions: String, pane: String) -> String? {
        let outputs = [Fixture.focusCommand: "", Fixture.listCommand: sessions, Fixture.inspectCommand: pane]
        return RexPaneFocuser.focusPane(Fixture.paneId) { arguments in
            outputs[arguments.joined(separator: " ")].map { Data($0.utf8) }
        }
    }
}
