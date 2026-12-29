import XCTest
@testable import notchi

@MainActor
final class ReadingStateTests: XCTestCase {
    private static let shortDuration: Duration = .milliseconds(50)
    private static let readingFPS = 3.0

    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders.
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        SessionStore.shared.setClaudeSessionNameBySessionIdResolverForTesting { _, _ in nil }
        // Keep the real last-used mascot preference out of tests.
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
    }

    override func tearDown() async throws {
        SessionData.minimumReadingDuration = SessionData.defaultMinimumReadingDuration
        SessionData.maximumReadingDuration = SessionData.defaultMaximumReadingDuration
        let sessionKeys = Array(SessionStore.shared.sessions.keys)
        sessionKeys.forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        try await super.tearDown()
    }

    func testWebToolsShowReading() {
        for tool in ["WebFetch", "WebSearch"] {
            let session = send(.preToolUse, tool: tool, sessionId: "reading-\(tool)")

            XCTAssertEqual(session.state.task, .reading, tool)
        }
    }

    func testWebToolLeavesTheSessionsOwnTaskWorking() {
        XCTAssertEqual(send(.preToolUse, tool: "WebFetch").task, .working)
    }

    func testFileReadShowsWorking() {
        XCTAssertEqual(send(.preToolUse, tool: "Read").state.task, .working)
    }

    func testCodexWebToolShowsWorking() {
        XCTAssertEqual(send(.preToolUse, tool: "WebSearch", provider: .codex).state.task, .working)
    }

    func testDevinsWebfetchShowsReading() throws {
        XCTAssertEqual(try sendDevinWebfetch("PreToolUse").state.task, .reading)
    }

    func testDevinsFinishedWebfetchShowsWorkingOnceTheMinimumPasses() async throws {
        SessionData.minimumReadingDuration = Self.shortDuration
        try sendDevinWebfetch("PreToolUse")
        let session = try sendDevinWebfetch("PostToolUse")

        _ = await waitUntil(timeout: 2) { session.state.task != .reading }

        XCTAssertEqual(session.state.task, .working)
    }

    func testSubagentsWebToolLeavesItsParentWorking() {
        send(.userPromptSubmitted)

        XCTAssertEqual(send(.preToolUse, tool: "WebFetch", agentId: "subagent").state.task, .working)
    }

    func testSubagentsWebToolShowsReadingOnItsMini() {
        let session = send(.preToolUse, tool: "WebFetch", agentId: "subagent")

        XCTAssertEqual(miniTasks(of: session), [.reading])
    }

    func testOnlyTheSubagentUsingTheWebShowsReading() {
        send(.preToolUse, tool: "WebFetch", agentId: "a-web")
        let session = send(.preToolUse, tool: "Bash", toolUseId: "other-call", agentId: "b-shell")

        XCTAssertEqual(session.subagents["a-web"]?.displayedTask, .reading)
        XCTAssertEqual(session.subagents["b-shell"]?.displayedTask, .working)
    }

    func testParentsWebToolLeavesItsSubagentWorking() {
        send(.subagentStarted, agentId: "subagent")

        XCTAssertEqual(miniTasks(of: send(.preToolUse, tool: "WebFetch")), [.working])
    }

    func testSubagentsFinishedWebToolShowsWorkingOnceTheMinimumPasses() async {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebFetch", agentId: "subagent")
        let session = send(.postToolUse, tool: "WebFetch", agentId: "subagent")

        _ = await waitUntil(timeout: 2) { self.miniTasks(of: session) != [.reading] }

        XCTAssertEqual(miniTasks(of: session), [.working])
    }

    func testParentStoppingKeepsItsBackgroundSubagentReading() {
        send(.preToolUse, tool: "WebFetch", agentId: "subagent")

        XCTAssertEqual(miniTasks(of: send(.stop)), [.reading])
    }

    func testSubagentsPermissionRequestShowsWaitingWithinTheMinimum() {
        send(.preToolUse, tool: "WebFetch", agentId: "subagent")

        XCTAssertEqual(miniTasks(of: send(.permissionRequest, tool: "WebFetch", agentId: "subagent")), [.waiting])
    }

    func testFinishedSubagentShowsIdleWithinTheMinimum() {
        send(.preToolUse, tool: "WebFetch", agentId: "subagent")
        let session = send(.subagentStop, agentId: "subagent")

        XCTAssertEqual(session.feedSubagent(id: "subagent")?.displayedTask, .idle)
    }

    func testResumedSubagentShowsWorkingNotItsLastReading() {
        send(.preToolUse, tool: "WebFetch", agentId: "subagent")
        send(.subagentStop, agentId: "subagent")

        XCTAssertEqual(miniTasks(of: send(.subagentStarted, agentId: "subagent")), [.working])
    }

    func testQuickWebToolStillShowsReadingAfterItFinishes() async throws {
        SessionData.minimumReadingDuration = .seconds(30)
        send(.preToolUse, tool: "WebFetch")
        let session = send(.postToolUse, tool: "WebFetch")

        try await Task.sleep(for: Self.shortDuration)

        XCTAssertEqual(session.state.task, .reading)
    }

    func testFinishedWebToolShowsWorkingOnceTheMinimumPasses() async {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebFetch")
        let session = send(.postToolUse, tool: "WebFetch")

        _ = await waitUntil(timeout: 2) { session.state.task != .reading }

        XCTAssertEqual(session.state.task, .working)
    }

    func testRunningWebToolKeepsReadingPastTheMinimum() async throws {
        SessionData.minimumReadingDuration = Self.shortDuration
        let session = send(.preToolUse, tool: "WebSearch")

        try await Task.sleep(for: Self.shortDuration * 4)

        XCTAssertEqual(session.state.task, .reading)
    }

    func testEarlierWebToolFinishingKeepsReadingForTheLatestOne() async throws {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebSearch", toolUseId: "first")
        send(.preToolUse, tool: "WebSearch", toolUseId: "second")
        let session = send(.postToolUse, tool: "WebSearch", toolUseId: "first")

        try await Task.sleep(for: Self.shortDuration * 4)

        XCTAssertEqual(session.state.task, .reading)
    }

    func testLatestWebToolFinishingKeepsReadingForAnEarlierOne() async throws {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebSearch", toolUseId: "first")
        send(.preToolUse, tool: "WebSearch", toolUseId: "second")
        let session = send(.postToolUse, tool: "WebSearch", toolUseId: "second")

        try await Task.sleep(for: Self.shortDuration * 4)

        XCTAssertEqual(session.state.task, .reading)
    }

    func testLastOfParallelWebToolsFinishingShowsWorking() async {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebSearch", toolUseId: "first")
        send(.preToolUse, tool: "WebSearch", toolUseId: "second")
        send(.postToolUse, tool: "WebSearch", toolUseId: "second")
        let session = send(.postToolUse, tool: "WebSearch", toolUseId: "first")

        _ = await waitUntil(timeout: 2) { session.state.task != .reading }

        XCTAssertEqual(session.state.task, .working)
    }

    func testOtherToolStartedAlongsideAWebToolKeepsReading() async throws {
        SessionData.minimumReadingDuration = .milliseconds(500)
        send(.preToolUse, tool: "WebSearch", toolUseId: "web")
        let session = send(.preToolUse, tool: "Bash", toolUseId: "shell")

        try await Task.sleep(for: .milliseconds(700))

        XCTAssertEqual(session.state.task, .reading)
    }

    func testToolStartedAfterTheMinimumEndsTheReadingOfAnUnreportedWebTool() async throws {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebFetch", toolUseId: "unreported")
        try await Task.sleep(for: Self.shortDuration * 2)

        XCTAssertEqual(send(.preToolUse, tool: "Bash", toolUseId: "next").state.task, .working)
    }

    func testUnreportedWebToolDoesNotHoldReadingAfterALaterOneFinishes() async throws {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebFetch", toolUseId: "unreported")
        try await Task.sleep(for: Self.shortDuration * 2)
        send(.preToolUse, tool: "WebFetch", toolUseId: "retry")
        let session = send(.postToolUse, tool: "WebFetch", toolUseId: "retry")

        _ = await waitUntil(timeout: 2) { session.state.task != .reading }

        XCTAssertEqual(session.state.task, .working)
    }

    func testFailedWebToolKeepsReadingWithinTheMinimum() throws {
        send(.preToolUse, tool: "WebFetch")

        XCTAssertEqual(try sendFailure(toolUseId: "web-call").state.task, .reading)
    }

    func testFailedWebToolRetriedWithinTheMinimumShowsWorkingOnceTheRetryFinishes() async throws {
        SessionData.minimumReadingDuration = .milliseconds(500)
        send(.preToolUse, tool: "WebFetch", toolUseId: "failed")
        try sendFailure(toolUseId: "failed")
        send(.preToolUse, tool: "WebFetch", toolUseId: "retry")
        let session = send(.postToolUse, tool: "WebFetch", toolUseId: "retry")

        _ = await waitUntil(timeout: 2) { session.state.task != .reading }

        XCTAssertEqual(session.state.task, .working)
    }

    func testSubagentsFailedWebToolShowsWorkingOnceTheMinimumPasses() async throws {
        SessionData.minimumReadingDuration = Self.shortDuration
        send(.preToolUse, tool: "WebFetch", agentId: "subagent")
        let session = try sendFailure(toolUseId: "web-call", agentId: "subagent")

        _ = await waitUntil(timeout: 2) { self.miniTasks(of: session) != [.reading] }

        XCTAssertEqual(miniTasks(of: session), [.working])
    }

    func testFailedToolShowsAsFailedInTheActivityFeed() throws {
        send(.preToolUse, tool: "WebFetch")

        XCTAssertEqual(try sendFailure(toolUseId: "web-call").recentEvents.map(\.status), [.error])
    }

    func testUnreportedWebToolStopsReadingAtTheMaximum() async {
        SessionData.maximumReadingDuration = Self.shortDuration
        let session = send(.preToolUse, tool: "WebFetch")

        _ = await waitUntil(timeout: 2) { session.state.task != .reading }

        XCTAssertEqual(session.state.task, .working)
    }

    func testPermissionRequestShowsWaitingWithinTheMinimum() {
        send(.preToolUse, tool: "WebFetch")

        XCTAssertEqual(send(.permissionRequest, tool: "WebFetch").state.task, .waiting)
    }

    func testPromptRightAfterAReplyShowsWorkingNotTheLastReading() {
        send(.preToolUse, tool: "WebFetch")
        send(.postToolUse, tool: "WebFetch")
        send(.stop)

        XCTAssertEqual(send(.userPromptSubmitted).state.task, .working)
    }

    func testStopShowsIdleWithinTheMinimum() {
        send(.preToolUse, tool: "WebFetch")
        send(.postToolUse, tool: "WebFetch")

        XCTAssertEqual(send(.stop).state.task, .idle)
    }

    func testReadingUsesItsOwnSheetInEveryMood() {
        let expectedSheets: [(NotchiSpriteFamily, String)] = [
            (.claude, "claude_reading_neutral"),
            (.devin, "devin_reading_neutral"),
        ]

        for (family, expectedSheet) in expectedSheets {
            for emotion in NotchiEmotion.allCases {
                XCTAssertEqual(
                    NotchiState(task: .reading, emotion: emotion, spriteFamily: family).spriteSheetName,
                    expectedSheet,
                    emotion.rawValue
                )
            }
        }
    }

    func testReadingPlaysAtItsOwnSpeed() {
        for family in [NotchiSpriteFamily.claude, .devin] {
            XCTAssertEqual(
                NotchiState(task: .reading, spriteFamily: family).animationFPS,
                Self.readingFPS,
                accuracy: 0.0001,
                family.rawValue
            )
        }
    }

    private func miniTasks(of session: SessionData) -> [NotchiTask] {
        IslandMini.minis(of: session, delegates: []).map(\.state.task)
    }

    private func waitUntil(timeout: TimeInterval, condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Goes through the adapter, so it covers the event name Claude Code sends.
    @discardableResult
    private func sendFailure(toolUseId: String, agentId: String? = nil) throws -> SessionData {
        var envelope = [
            "session_id": "reading",
            "cwd": "/tmp",
            "event": "PostToolUseFailure",
            "status": "error",
            "tool": "WebFetch",
            "tool_use_id": toolUseId,
        ]
        envelope["agent_id"] = agentId
        let data = try JSONSerialization.data(withJSONObject: envelope)
        let event = try ClaudeProviderAdapter().normalize(JSONDecoder().decode(AgentHookEnvelope.self, from: data))
        return try SessionStore.shared.process(XCTUnwrap(event))
    }

    /// Goes through the adapter, so it covers the tool name Devin sends. Devin's docs list no tool id.
    @discardableResult
    private func sendDevinWebfetch(_ event: String) throws -> SessionData {
        let data = try JSONSerialization.data(withJSONObject: [
            "provider": "devin",
            "session_id": "reading",
            "cwd": "/tmp",
            "event": event,
            "status": event == "PreToolUse" ? "running_tool" : "processing",
            "tool": "webfetch",
        ])
        let hookEvent = try DevinProviderAdapter().normalize(JSONDecoder().decode(AgentHookEnvelope.self, from: data))
        return try SessionStore.shared.process(XCTUnwrap(hookEvent))
    }

    @discardableResult
    private func send(
        _ event: NormalizedAgentEvent,
        tool: String? = nil,
        toolUseId: String = "web-call",
        provider: AgentProvider = .claude,
        agentId: String? = nil,
        sessionId: String = "reading"
    ) -> SessionData {
        let status = switch event {
        case .preToolUse: "running_tool"
        case .stop, .permissionRequest: "waiting_for_input"
        default: "processing"
        }
        return SessionStore.shared.process(
            HookEvent(
                provider: provider,
                rawSessionId: sessionId,
                transcriptPath: nil,
                cwd: "/tmp",
                event: event,
                status: status,
                tool: tool,
                toolInput: nil,
                toolUseId: tool == nil ? nil : toolUseId,
                userPrompt: event == .userPromptSubmitted ? "Look this up" : nil,
                permissionMode: nil,
                interactive: true,
                agentId: agentId
            )
        )
    }
}
