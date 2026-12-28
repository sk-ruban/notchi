import XCTest
@testable import notchi

final class DevinCloudSessionDiffTests: XCTestCase {
    private let working = DevinCloudSessionDiffTests.session("a", detail: "working")
    private let waiting = DevinCloudSessionDiffTests.session("a", detail: "waiting_for_user")

    func testFirstPollShowsASessionThatIsWorking() {
        let expectedChanges: [DevinCloudChange] = [.working(working)]

        XCTAssertEqual(changes(to: [working], isFirstPoll: true), expectedChanges)
    }

    func testFirstPollDoesNotAnnounceASessionAlreadyWaiting() {
        let expectedChanges: [DevinCloudChange] = []

        XCTAssertEqual(changes(to: [waiting], isFirstPoll: true), expectedChanges)
    }

    func testSessionAlreadyWaitingOnTheFirstPollIsShownOnceItWorksAgain() {
        let expectedChanges: [DevinCloudChange] = [.working(working)]
        let tracked = track([waiting], isFirstPoll: true)

        XCTAssertEqual(changes(from: tracked, to: [working]), expectedChanges)
    }

    func testLaterPollAnnouncesANewSessionThatIsWaiting() {
        let expectedChanges: [DevinCloudChange] = [.waitingForUser(waiting)]

        XCTAssertEqual(changes(to: [waiting], isFirstPoll: false), expectedChanges)
    }

    func testWorkingSessionThatStopsForTheUserIsAnnouncedAsWaiting() {
        let expectedChanges: [DevinCloudChange] = [.waitingForUser(waiting)]

        XCTAssertEqual(changes(from: track([working]), to: [waiting]), expectedChanges)
    }

    func testUnchangedSessionProducesNoChange() {
        let expectedChanges: [DevinCloudChange] = []

        XCTAssertEqual(changes(from: track([working]), to: [working]), expectedChanges)
    }

    func testSuspendedSessionEnds() {
        let expectedChanges: [DevinCloudChange] = [.ended(sessionId: "a")]
        let suspended = Self.session("a", status: "suspended", detail: "inactivity")

        XCTAssertEqual(changes(from: track([working]), to: [suspended]), expectedChanges)
    }

    func testSessionMissingFromTheListEnds() {
        let expectedChanges: [DevinCloudChange] = [.ended(sessionId: "a")]

        XCTAssertEqual(changes(from: track([working]), to: []), expectedChanges)
    }

    func testWorkingChildStartsAsASubagentOfItsParent() {
        let child = Self.session("child", detail: "working", parent: "a")
        let expectedChanges: [DevinCloudChange] = [.working(working), .subagentStarted(child, parent: working)]

        XCTAssertEqual(changes(to: [child, working], isFirstPoll: true), expectedChanges)
    }

    func testGrandchildStartsAsASubagentOfTheTopmostSession() {
        let child = Self.session("child", detail: "working", parent: "a")
        let grandchild = Self.session("grandchild", detail: "working", parent: "child")
        let expectedChanges: [DevinCloudChange] = [
            .working(working),
            .subagentStarted(child, parent: working),
            .subagentStarted(grandchild, parent: working),
        ]

        XCTAssertEqual(changes(to: [grandchild, child, working], isFirstPoll: true), expectedChanges)
    }

    func testChildWaitingOnTheUserIsNotShownUnderItsParent() {
        let child = Self.session("child", detail: "waiting_for_user", parent: "a")
        let expectedChanges: [DevinCloudChange] = [.working(working)]

        XCTAssertEqual(changes(to: [child, working], isFirstPoll: true), expectedChanges)
    }

    func testChildThatStopsWorkingStopsAsASubagent() {
        let child = Self.session("child", detail: "working", parent: "a")
        let finishedChild = Self.session("child", status: "suspended", detail: "inactivity", parent: "a")
        let expectedChanges: [DevinCloudChange] = [.subagentStopped(subagentId: "child", parent: working)]

        XCTAssertEqual(changes(from: track([working, child]), to: [working, finishedChild]), expectedChanges)
    }

    func testChildOutlivingItsParentBecomesItsOwnSession() {
        let child = Self.session("child", detail: "working", parent: "a")
        let expectedChanges: [DevinCloudChange] = [.ended(sessionId: "a"), .working(child)]

        XCTAssertEqual(changes(from: track([working, child]), to: [child]), expectedChanges)
    }

    func testChildOfASessionThatIsNotLiveIsShownAsItsOwnSession() {
        let child = Self.session("child", detail: "working", parent: "a")
        let suspendedParent = Self.session("a", status: "suspended", detail: "inactivity")
        let expectedChanges: [DevinCloudChange] = [.working(child)]

        XCTAssertEqual(changes(to: [suspendedParent, child], isFirstPoll: true), expectedChanges)
    }

    func testSessionsNamingEachOtherAsParentAreNotShown() {
        let first = Self.session("a", detail: "working", parent: "b")
        let second = Self.session("b", detail: "working", parent: "a")
        let expectedChanges: [DevinCloudChange] = []

        XCTAssertEqual(changes(to: [first, second], isFirstPoll: true), expectedChanges)
    }

    private static func session(
        _ id: String,
        status: String = "running",
        detail: String?,
        parent: String? = nil
    ) -> DevinCloudSession {
        DevinCloudSession(
            id: id,
            status: status,
            statusDetail: detail,
            parentSessionId: parent
        )
    }

    private func track(_ sessions: [DevinCloudSession], isFirstPoll: Bool = false) -> [String: DevinCloudTrackedSession] {
        DevinCloudSessionDiff.changes(from: [:], to: sessions, isFirstPoll: isFirstPoll).tracked
    }

    private func changes(
        from tracked: [String: DevinCloudTrackedSession] = [:],
        to sessions: [DevinCloudSession],
        isFirstPoll: Bool = false
    ) -> [DevinCloudChange] {
        DevinCloudSessionDiff.changes(from: tracked, to: sessions, isFirstPoll: isFirstPoll).changes
    }
}
