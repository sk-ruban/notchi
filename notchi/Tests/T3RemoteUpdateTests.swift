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

    // MARK: - Agents and spend

    private static let agentJSON = """
        {"instanceId": "claudeAgent_claude_personal", "driver": "claudeAgent", "displayName": "Claude Personal",
         "continuation": {"groupKey": "claude:home:/Users/me/.claude-personal"}, "enabled": true, "installed": true, "status": "ready",
         "auth": {"status": "authenticated", "type": "max", "label": "Claude Max Subscription", "email": "me@home.example"},
         "checkedAt": "2026-12-30T06:24:36.562Z",
         "usageLimits": {"checkedAt": "2026-12-30T06:24:48.324Z", "windows": [
             {"id": "five_hour", "kind": "session", "label": "Session", "usedPercent": 5, "resetsAt": "2026-12-30T08:44:35.000Z",
              "windowDurationMins": 300},
             {"id": "monthly_spend", "kind": "monthly", "label": "Monthly spend", "usedPercent": 62.78}]},
         "catalogDigest": "d4a1027f36f1bf27"}
        """
    private static let expectedAgent = T3RemoteAgent(
        instanceId: "claudeAgent_claude_personal",
        driver: "claudeAgent",
        enabled: true,
        displayName: "Claude Personal",
        auth: .init(email: "me@home.example"),
        usageLimits: .init(checkedAt: "2026-12-30T06:24:48.324Z", windows: [
            .init(label: "Session", usedPercent: 5, resetsAt: "2026-12-30T08:44:35.000Z", windowDurationMins: 300),
            .init(label: "Monthly spend", usedPercent: 62.78),
        ]),
        continuation: .init(groupKey: "claude:home:/Users/me/.claude-personal")
    )

    func testAgentsAreReadFromT3CodesStateAndFromWhatChangesInIt() throws {
        let agents = [T3RemoteUpdate.agents([Self.expectedAgent])]

        XCTAssertEqual(
            try updates(#"{"version": 1, "type": "snapshot", "config": {"cwd": "/", "providers": [\#(Self.agentJSON)], "settings": {}}}"#),
            agents
        )
        XCTAssertEqual(
            try updates(#"{"version": 1, "type": "providerStatusDeltas", "payload": {"providers": [\#(Self.agentJSON)]}}"#),
            agents
        )
    }

    func testAgentInAShapeNotchiDoesNotKnowLeavesTheOthersListed() throws {
        XCTAssertEqual(
            try updates(#"{"version": 1, "type": "snapshot", "config": {"providers": [{"instanceId": 7}, \#(Self.agentJSON)]}}"#),
            [.agents([Self.expectedAgent])]
        )
    }

    func testChangeToT3CodesSettingsDoesNotEmptyTheListOfAgents() throws {
        XCTAssertEqual(try updates(#"{"version": 1, "type": "settingsUpdated", "payload": {"settings": {}}}"#), [])
    }

    func testAnswerAboutSpendIsSortedByFolderDayAndModel() throws {
        let expectedSpend = T3RemoteSpend(buckets: [
            .init(provider: .claude, path: "/Users/me/.claude"): [
                "2026-12-28": ["claude-opus-5-6": ModelTokenTotals(
                    input: 3_436, cacheRead: 760_369_894, cacheCreation: 8_820_388, output: 3_247_865,
                    costNanos: 287_608_126_800, requestCount: 1_546, pricedCount: 1_546
                )],
                "2026-12-29": ["claude-haiku-4-5": ModelTokenTotals(input: 10, output: 5, requestCount: 3, pricedCount: 1)],
            ],
            .init(provider: .claude, path: "/Users/me/.claude-personal"): [:],
            .init(provider: .codex, path: "/Users/me/.codex"): [
                "2026-12-29": ["gpt-5.5": ModelTokenTotals(
                    input: 100_000, cacheRead: 100_000, output: 60_000, costNanos: 2_350_000_000, requestCount: 1, pricedCount: 1
                )],
            ],
        ], undecidedAgentIds: ["claudeAgent_new"])
        let answer = """
            {"_tag": "Exit", "requestId": "3", "exit": {"_tag": "Success", "value": {
              "contractVersion": 6, "readAt": "2026-12-30T06:24:46.890Z", "timeZone": "America/Los_Angeles",
              "sinceDay": "2025-12-30", "untilDay": "2026-12-29", "buckets": [
                {"day": "2026-12-28", "provider": "claude", "model": "claude-opus-5-6", "sourcePath": "/Users/me/.claude/projects",
                 "totals": {"uncachedInputTokens": 3436, "cachedInputTokens": 760369894, "cacheCreationTokens": 8820388,
                            "outputTokens": 3247865, "reasoningTokens": 1601398},
                 "costUsd": 287.6081268, "cacheSavingsUsd": 2889.4, "costSource": "modelPriced", "records": 1546, "unpricedRecords": 0, "sessions": 16},
                {"day": "2026-12-29", "provider": "claude", "model": "claude-haiku-4-5-20251001", "sourcePath": "/Users/me/.claude/projects",
                 "totals": {"uncachedInputTokens": 10, "cachedInputTokens": 0, "cacheCreationTokens": 0, "outputTokens": 5, "reasoningTokens": 0},
                 "costUsd": 0, "cacheSavingsUsd": 0, "costSource": "unpriced", "records": 3, "unpricedRecords": 2, "sessions": 1},
                {"day": "2026-12-29", "provider": "codex", "model": "gpt-5.5", "sourcePath": "/Users/me/.codex/sessions",
                 "totals": {"uncachedInputTokens": 100000, "cachedInputTokens": 100000, "cacheCreationTokens": 0, "outputTokens": 60000,
                            "reasoningTokens": 1000},
                 "costUsd": 2.35, "cacheSavingsUsd": 0.1, "costSource": "modelPriced", "records": 1, "unpricedRecords": 0, "sessions": 1},
                {"day": "2026-12-29", "provider": "grok", "model": "grok-5", "sourcePath": "/Users/me/.grok/sessions",
                 "totals": {"uncachedInputTokens": 1, "cachedInputTokens": 0, "cacheCreationTokens": 0, "outputTokens": 1, "reasoningTokens": 0},
                 "costUsd": 1, "cacheSavingsUsd": 0, "costSource": "modelPriced", "records": 1, "unpricedRecords": 0, "sessions": 1}],
              "sources": [
                {"fingerprint": {"hostId": "mac", "provider": "claude", "resolvedHomePath": "/Users/me/.claude/projects", "volumeId": "1:2"}, "status": "ok"},
                {"fingerprint": {"hostId": "mac", "provider": "claude", "resolvedHomePath": "/Users/me/.claude-personal/projects", "volumeId": "1:3"}, "status": "ok"},
                {"fingerprint": {"hostId": "mac", "provider": "codex", "resolvedHomePath": "/Users/me/.codex/sessions", "volumeId": "1:4"}, "status": "ok"},
                {"fingerprint": {"hostId": "mac", "provider": "grok", "resolvedHomePath": "/Users/me/.grok/sessions", "volumeId": "1:5"}, "status": "ok"}],
              "accessRequests": [{"instanceId": "claudeAgent_new", "driver": "claudeAgent", "provider": "claude", "paths": ["/Users/me/.claude-new/projects"]}]}}}
            """

        XCTAssertEqual(try T3RemoteMessage.messages(in: answer).flatMap(\.updates), [.spend(expectedSpend)])
    }

    func testFoldersT3CodeCouldNotReadAllOfAreIncomplete() throws {
        let sources = [("ok", false), ("partial", false), ("failed", false), ("ok", true)].enumerated().map { index, source in
            """
            {"fingerprint": {"provider": "claude", "resolvedHomePath": "/\(index)/projects"}, "status": "\(source.0)", "refreshing": \(source.1)}
            """
        }
        let answer = """
            {"_tag": "Exit", "requestId": "3", "exit": {"_tag": "Success", "value": {"buckets": [], "sources": [\(sources.joined(separator: ","))]}}}
            """

        guard case .spend(let spend)? = try T3RemoteMessage.messages(in: answer).flatMap(\.updates).first else {
            return XCTFail("Expected an answer about spend")
        }

        XCTAssertEqual(spend.incompleteFolders.map(\.path).sorted(), ["/1", "/2", "/3"])
    }

    func testAnswerToAnotherCallIsNoUpdate() throws {
        let answer = #"{"_tag": "Exit", "requestId": "4", "exit": {"_tag": "Success", "value": {"providers": []}}}"#

        XCTAssertEqual(try T3RemoteMessage.messages(in: answer).flatMap(\.updates), [])
    }

    // MARK: - Helpers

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
