import XCTest
@testable import notchi

/// The messages here are T3 Code's own, recorded from its live feed and cut down.
final class T3RemoteUpdateTests: XCTestCase {
    private static let threadJSON = """
        {"createdBy": "user", "id": "a", "projectId": "p", "title": "Fix the login redirect", "providerInstanceId": "claudeAgent",
         "modelSelection": {"instanceId": "claudeAgent", "model": "claude-opus-5-5"}, "branch": "main", "pullRequests": [],
         "lineage": {"parentThreadId": null, "relationshipToParent": null, "rootThreadId": "a"},
         "activeRunId": "run-1", "activityRunStartedAt": "2026-12-29T22:24:39.722Z", "activityRunStatus": "running",
         "latestRunRequestedAt": "2026-12-29T22:24:39.607Z", "latestRunCompletedAt": null,
         "latestRunStopRequested": false, "latestRunQuiet": false, "latestRunBackgroundWake": false, "status": "running", "lastError": null,
         "pendingRuntimeRequest": {"id": "item-7", "kind": "user_input", "createdAt": "2026-12-29T22:33:35.305Z", "blocking": true, "userOnly": true},
         "latestVisibleMessage": null, "pendingBackgroundTasks": [], "runningSubagentCount": 1,
         "archivedAt": null, "settledOverride": null, "snoozedUntil": null}
        """
    private static let expectedThread = T3RemoteThread(
        id: "a",
        title: "Fix the login redirect",
        providerInstanceId: "claudeAgent",
        status: "running",
        activityRunStatus: "running",
        activityRunStartedAt: "2026-12-29T22:24:39.722Z",
        activeRunId: "run-1",
        latestRunRequestedAt: "2026-12-29T22:24:39.607Z",
        latestRunStopRequested: false,
        latestRunQuiet: false,
        latestRunBackgroundWake: false,
        pendingRuntimeRequest: .init(kind: "user_input", createdAt: "2026-12-29T22:33:35.305Z", userOnly: true),
        pendingBackgroundTasks: [],
        runningSubagentCount: 1,
        branch: "main",
        pullRequests: [],
        lineage: .init()
    )
    private static let questionJSON = """
        {"id": "item-5", "threadId": "a", "runId": "run-1", "ordinal": 1000005, "status": "waiting", "title": null,
         "startedAt": "2026-12-29T22:33:35.006Z", "type": "user_input_request", "requestId": "request-1",
         "questions": [{"id": "q", "header": "Database", "question": "Which database?", "multiSelect": false,
                        "options": [{"label": "SQLite", "description": "Fast"}]}]}
        """
    private static let expectedQuestion = T3RemoteItem(
        id: "item-5",
        threadId: "a",
        type: "user_input_request",
        ordinal: 1_000_005,
        status: "waiting",
        startedAt: "2026-12-29T22:33:35.006Z",
        questions: [.init(question: "Which database?", header: "Database", options: [.init(label: "SQLite", description: "Fast")])]
    )

    func testListHoldsItsThreads() throws {
        XCTAssertEqual(
            try updates(#"{"kind": "snapshot", "snapshot": {"threads": [\#(Self.threadJSON)], "archivedThreads": [], "projects": []}}"#),
            [.list([Self.expectedThread])]
        )
    }

    func testProjectDetailsSentRightAfterTheListDoNotEmptyIt() throws {
        let details = """
            {"kind": "snapshot", "snapshot": {"threads": [], "archivedThreads": [], "projects": [{"id": "p", "title": "webapp"}]},
             "resolvedRepositoryIdentityRoots": ["/work/webapp"]}
            """

        XCTAssertEqual(try updates(details), [.other])
    }

    func testThreadInAShapeNotchiDoesNotKnowLeavesTheOthersListed() throws {
        XCTAssertEqual(
            try updates(#"{"kind": "snapshot", "snapshot": {"threads": [{"id": 7}, \#(Self.threadJSON)]}}"#),
            [.list([Self.expectedThread])]
        )
    }

    func testChangedThreadIsReadWhole() throws {
        XCTAssertEqual(
            try updates(#"{"kind": "thread.updated", "sequence": 9, "location": "active", "thread": \#(Self.threadJSON)}"#),
            [.thread(Self.expectedThread)]
        )
    }

    func testWorkLeftToTheUserIsReadWithWhatItIs() throws {
        let thread = """
            {"id": "a", "title": "Sign me in", "providerInstanceId": "claudeAgent", "status": "completed", "activityRunStatus": null,
             "latestRunRequestedAt": "2026-12-30T00:30:36.770Z", "latestRunCompletedAt": "2026-12-30T00:30:37.499Z",
             "pendingBackgroundTasks": [{"taskId": "bash_1", "description": "Wait for the GitHub sign-in", "awaited": true,
                                         "needsUserAction": true, "needsUserActionAt": "2026-12-30T00:30:37.359Z", "kind": "command"}]}
            """
        let expectedThread = T3RemoteThread(
            id: "a",
            title: "Sign me in",
            providerInstanceId: "claudeAgent",
            status: "completed",
            latestRunRequestedAt: "2026-12-30T00:30:36.770Z",
            latestRunCompletedAt: "2026-12-30T00:30:37.499Z",
            pendingBackgroundTasks: [.init(
                taskId: "bash_1", kind: "command", description: "Wait for the GitHub sign-in", awaited: true, needsUserAction: true
            )]
        )

        XCTAssertEqual(
            try updates(#"{"kind": "thread.updated", "sequence": 9, "location": "active", "thread": \#(thread)}"#),
            [.thread(expectedThread)]
        )
    }

    func testThreadIsOnlyRemovedFromTheActiveList() throws {
        XCTAssertEqual(
            try updates(#"{"kind": "thread.removed", "location": "active", "threadId": "a"}"#),
            [.threadRemoved(id: "a")]
        )
        // Unarchiving a thread takes it out of the archive.
        XCTAssertEqual(try updates(#"{"kind": "thread.removed", "location": "archive", "threadId": "a"}"#), [.other])
    }

    func testTimelineHoldsItsItems() throws {
        let timeline = """
            {"kind": "snapshot", "snapshotSequence": 3, "projection": {"thread": {"id": "a"}, "runs": [],
             "visibleTurnItems": [{"position": 0, "visibility": "local", "item": \(Self.questionJSON)}]}}
            """

        XCTAssertEqual(try updates(timeline), [.timeline(threadId: "a", items: [Self.expectedQuestion])])
    }

    func testOnlyItemEventsAreUsed() throws {
        XCTAssertEqual(
            try updates(#"{"kind": "event", "event": {"type": "turn-item.updated", "payload": \#(Self.questionJSON)}}"#),
            [.item(Self.expectedQuestion)]
        )
        XCTAssertEqual(try updates(runEvent(status: "completed")), [.other])
    }

    func testRolledBackRunIsReportedWithItsThread() throws {
        XCTAssertEqual(try updates(runEvent(status: "rolled_back")), [.rolledBack(threadId: "a")])
    }

    func testApprovalIsShownWithWhatItIsFor() throws {
        let approval = """
            {"id": "item-6", "threadId": "a", "ordinal": 1000005, "status": "waiting", "type": "approval_request",
             "requestId": "request-1", "requestKind": "command", "prompt": "rm -rf build"}
            """

        guard case .item(let item)? = try updates(#"{"kind": "event", "event": {"type": "turn-item.updated", "payload": \#(approval)}}"#).first else {
            return XCTFail("Expected an item")
        }

        XCTAssertEqual(item.pendingQuestions.map(\.question), ["rm -rf build"])
    }

    func testApprovalStillGetsACardWhenT3CodeDoesNotSayWhatItIsFor() {
        let expectedCard = [PendingQuestion(question: "Waiting for you", header: "Permission Request", options: [])]
        let approval = T3RemoteItem(id: "item-6", threadId: "a", type: "approval_request", ordinal: 1_000_005, status: "waiting")

        XCTAssertEqual(approval.pendingQuestions, expectedCard)
    }

    func testPasswordCardIsReadWithWhatItAsksFor() throws {
        let card = """
            {"id": "item-7", "threadId": "a", "runId": "run-1", "ordinal": 1000005, "status": "waiting", "title": "npm token",
             "startedAt": "2026-12-30T00:28:28.989Z", "completedAt": null, "type": "secret_request", "label": "npm token",
             "reason": "To publish the package", "secretStatus": "pending"}
            """
        let expectedCard = T3RemoteItem(
            id: "item-7",
            threadId: "a",
            type: "secret_request",
            ordinal: 1_000_005,
            status: "waiting",
            startedAt: "2026-12-30T00:28:28.989Z",
            reason: "To publish the package",
            label: "npm token"
        )

        XCTAssertEqual(
            try updates(#"{"kind": "event", "event": {"type": "turn-item.updated", "payload": \#(card)}}"#),
            [.item(expectedCard)]
        )
    }

    private func runEvent(status: String) -> String {
        """
        {"kind": "event", "sequence": 9, "event": {"id": "event-1", "threadId": "a", "type": "run.updated",
         "payload": {"id": "run-2", "threadId": "a", "ordinal": 2, "status": "\(status)"}}}
        """
    }

    /// The updates in one of the feed's messages, as T3 Code wraps them.
    private func updates(_ value: String) throws -> [T3RemoteUpdate] {
        try T3RemoteMessage.messages(in: #"{"_tag": "Chunk", "requestId": "1", "values": [\#(value)]}"#).flatMap(\.updates)
    }
}
