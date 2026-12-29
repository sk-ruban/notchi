import Foundation
import os
import XCTest
@testable import notchi

@MainActor
final class NotchiStateMachineTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders.
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        // Keep the real last-used mascot preference out of tests.
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
    }

    override func tearDown() async throws {
        let sessionKeys = Array(SessionStore.shared.sessions.keys)
        sessionKeys.forEach { SessionStore.shared.dismissSession($0) }
        NotchiStateMachine.shared.resetTestingHooks()
        SessionStore.shared.resetTestingHooks()
        CodexUsageService.shared.clear()
        try await super.tearDown()
    }

    func testAssistantMessagesWakeIdleAndSleepingInteractiveSessionsWithActiveWatcher() {
        let stateMachine = NotchiStateMachine.shared
        let result = ParseResult(messages: [makeAssistantMessage()], interrupted: false)

        for initialTask in [NotchiTask.idle, .sleeping] {
            let sessionId = "wake-\(initialTask.rawValue)-\(UUID().uuidString)"
            let session = makeInteractiveSession(sessionId: sessionId)
            session.updateTask(initialTask)
            session.updateProcessingState(isProcessing: false)

            stateMachine.reconcileFileSyncResult(result, for: session.sessionKey, hasActiveWatcher: true)

            XCTAssertEqual(session.task, .working)
            XCTAssertTrue(session.isProcessing)

            SessionStore.shared.dismissSession(session.sessionKey)
        }
    }

    func testAssistantMessagesDoNotWakeIdleSessionAfterStopWithoutWatcher() {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "stop-\(UUID().uuidString)"
        let session = makeInteractiveSession(sessionId: sessionId)

        _ = SessionStore.shared.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        XCTAssertEqual(session.task, .idle)
        XCTAssertFalse(session.isProcessing)

        let result = ParseResult(messages: [makeAssistantMessage()], interrupted: false)
        SessionStore.shared.recordAssistantMessages(result.messages, for: session.sessionKey)
        stateMachine.reconcileFileSyncResult(result, for: session.sessionKey, hasActiveWatcher: false)

        XCTAssertEqual(session.task, .idle)
        XCTAssertFalse(session.isProcessing)
    }

    func testCodexSubagentShowsItsOwnCommandsUntilItsTranscriptSaysItFinished() async throws {
        let expectedLabel = "Count txt"
        let expectedCommands: [String?] = ["ls *.txt"]
        let codex = try await startCodexSession()
        try codex.writeSubagentTranscript()
        try append(codex.subagentStarted, to: codex.parentTranscript)
        let session = try XCTUnwrap(SessionStore.shared.session(for: codex.sessionKey))

        let appeared = await waitUntil(timeout: 3) { session.subagents[codex.threadId]?.events.isEmpty == false }
        XCTAssertTrue(appeared)
        XCTAssertEqual(session.subagents[codex.threadId]?.label, expectedLabel)
        XCTAssertEqual(session.subagents[codex.threadId]?.events.map(\.description), expectedCommands)

        try append(#"{"type":"event_msg","ordinal":4,"payload":{"type":"task_complete","turn_id":"turn-1"}}"#, to: codex.subagentTranscript)
        let finished = await waitUntil(timeout: 3) { session.subagents.isEmpty }

        XCTAssertTrue(finished)
    }

    func testCodexSubagentAppearsWhenItsTranscriptIsWrittenAfterItsParentNamesIt() async throws {
        let codex = try await startCodexSession()
        try append(codex.subagentStarted, to: codex.parentTranscript)
        try await Task.sleep(for: .milliseconds(500))

        try codex.writeSubagentTranscript()
        let session = try XCTUnwrap(SessionStore.shared.session(for: codex.sessionKey))
        let appeared = await waitUntil(timeout: 3) { session.subagents[codex.threadId] != nil }

        XCTAssertTrue(appeared)
    }

    func testRunningCodexSubagentReturnsWithItsDismissedSession() async throws {
        let expectedLabel = "Count txt"
        let codex = try await startCodexSession()
        try codex.writeSubagentTranscript()
        try append(codex.subagentStarted, to: codex.parentTranscript)
        let appeared = await waitUntil(timeout: 3) {
            SessionStore.shared.session(for: codex.sessionKey)?.subagents.isEmpty == false
        }
        XCTAssertTrue(appeared, "precondition: the subagent is running")

        NotchiStateMachine.shared.dismissSession(matchingStableId: codex.sessionKey.stableId)
        sendCodexPrompt(codex)
        try append(
            #"{"type":"response_item","ordinal":4,"payload":{"type":"custom_tool_call","name":"exec","call_id":"later-call","input":"tools.exec_command({cmd:\"wc -l a.txt\"})"}}"#,
            to: codex.subagentTranscript
        )
        let session = try XCTUnwrap(SessionStore.shared.session(for: codex.sessionKey))
        _ = await waitUntil(timeout: 3) { session.subagents[codex.threadId] != nil }

        XCTAssertEqual(session.subagents[codex.threadId]?.label, expectedLabel)
    }

    func testDismissingACodexSessionClosesItsRunningSubagentsTranscript() async throws {
        let expectedOpenCount = 0
        let codex = try await startCodexSession()
        try codex.writeSubagentTranscript()
        try append(codex.subagentStarted, to: codex.parentTranscript)
        let appeared = await waitUntil(timeout: 3) {
            SessionStore.shared.session(for: codex.sessionKey)?.subagents.isEmpty == false
        }
        XCTAssertTrue(appeared, "precondition: the subagent is running")

        NotchiStateMachine.shared.dismissSession(matchingStableId: codex.sessionKey.stableId)
        // The watcher closes its file after it's cancelled.
        _ = await waitUntil(timeout: 1) { self.openFileCount(named: codex.subagentTranscript.lastPathComponent) == expectedOpenCount }

        XCTAssertEqual(openFileCount(named: codex.subagentTranscript.lastPathComponent), expectedOpenCount)
    }

    private func openFileCount(named name: String) -> Int {
        (0..<getdtablesize()).count { descriptor in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(descriptor, F_GETPATH, &path) == 0 && String(cString: path).hasSuffix("/" + name)
        }
    }

    func testCodexReplyWithoutToolCallsKeepsItsSessionAwake() async throws {
        SessionData.sleepDelay = .seconds(2)
        addTeardownBlock { @MainActor in SessionData.sleepDelay = SessionData.defaultSleepDelay }
        let codex = try await startCodexSession()
        try await Task.sleep(for: .seconds(1))

        try append(
            #"{"timestamp":"2026-04-11T04:00:00.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Still thinking"}]}}"#,
            to: codex.parentTranscript
        )
        // Past the first deadline, but not the one the reply starts.
        try await Task.sleep(for: .milliseconds(1300))

        XCTAssertEqual(SessionStore.shared.session(for: codex.sessionKey)?.task, .working)
    }

    private struct CodexSessionFixture {
        let sessionKey: ProviderSessionKey
        let threadId: String
        let parentTranscript: URL
        let subagentTranscript: URL

        var subagentStarted: String {
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"SubAgentActivity","kind":"started","agent_thread_id":"\#(threadId)","agent_path":"/root/count_txt"}}}"#
        }

        /// Opens with a copy of the parent's history, which isn't the subagent's own work.
        func writeSubagentTranscript() throws {
            try """
            {"type":"session_meta","ordinal":0,"payload":{"subagent_history_start_ordinal":2}}
            {"type":"response_item","ordinal":1,"payload":{"type":"custom_tool_call","name":"exec","call_id":"parent-call","input":"tools.exec_command({cmd:\\"pwd\\"})"}}
            {"type":"event_msg","ordinal":2,"payload":{"type":"task_started","turn_id":"turn-1"}}
            {"type":"response_item","ordinal":3,"payload":{"type":"custom_tool_call","name":"exec","call_id":"own-call","input":"tools.exec_command({cmd:\\"ls *.txt\\"})"}}

            """.write(to: subagentTranscript, atomically: true, encoding: .utf8)
        }
    }

    private func startCodexSession() async throws -> CodexSessionFixture {
        let threadId = codexThreadId(createdAt: Date())
        let sessionsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-sessions-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: sessionsFolder) }
        let dayFolder = sessionsFolder.appendingPathComponent(Date().formatted(.verbatim(
            "\(year: .defaultDigits)/\(month: .twoDigits)/\(day: .twoDigits)",
            timeZone: .current,
            calendar: Calendar(identifier: .gregorian)
        )))
        try FileManager.default.createDirectory(at: dayFolder, withIntermediateDirectories: true)
        let codex = CodexSessionFixture(
            sessionKey: ProviderSessionKey(provider: .codex, rawSessionId: "codex-subagent-\(UUID().uuidString)"),
            threadId: threadId,
            parentTranscript: dayFolder.appendingPathComponent("rollout-parent.jsonl"),
            subagentTranscript: dayFolder.appendingPathComponent("rollout-\(threadId).jsonl")
        )
        try "{}\n".write(to: codex.parentTranscript, atomically: true, encoding: .utf8)
        sendCodexPrompt(codex)
        try await Task.sleep(for: .milliseconds(200))
        return codex
    }

    private func sendCodexPrompt(_ codex: CodexSessionFixture) {
        NotchiStateMachine.shared.handleEvent(makeEvent(
            sessionId: codex.sessionKey.rawSessionId,
            provider: .codex,
            transcriptPath: codex.parentTranscript.path,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "count files"
        ))
    }

    /// Codex thread ids are UUIDv7s, which start with their creation time in milliseconds.
    private func codexThreadId(createdAt date: Date) -> String {
        let time = String(format: "%012llx", UInt64(date.timeIntervalSince1970 * 1000))
        return "\(time.prefix(8))-\(time.suffix(4))-7000-8000-\(UUID().uuidString.suffix(12).lowercased())"
    }

    private func append(_ line: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
    }

    func testDevinSubagentTakesItsToolCallsOutOfTheParentsFeedAndFinishes() async {
        let expectedTitle = "Count txt files"
        let expectedTools: [String?] = ["Glob"]
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-subagent-\(UUID().uuidString)")
        let isFinished = OSAllocatedUnfairLock(initialState: false)
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(50)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            [DevinSubagent(id: "agent-1", isFinished: isFinished.withLock { $0 }, toolUseIds: ["call-1"])]
        }

        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        // Devin reports a subagent's tool calls as if its parent made them.
        sendDevin(.preToolUse, to: sessionKey, tool: "Glob", toolUseId: "call-1")
        sendDevin(.postToolUse, to: sessionKey, tool: "Glob", toolUseId: "call-1")
        let session = SessionStore.shared.session(for: sessionKey)
        let moved = await waitUntil(timeout: 3) { session?.subagents["agent-1"]?.events.isEmpty == false }
        XCTAssertTrue(moved)
        XCTAssertEqual(session?.subagents["agent-1"]?.title, expectedTitle)
        XCTAssertEqual(session?.subagents["agent-1"]?.events.map(\.tool), expectedTools)
        XCTAssertEqual(session?.recentEvents.map(\.toolUseId), ["run-1"])

        isFinished.withLock { $0 = true }
        let finished = await waitUntil(timeout: 3) { session?.subagents.isEmpty == true }

        XCTAssertTrue(finished)
    }

    func testDevinSubagentAskedForWhileChecksAreEndingStillAppears() async {
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-late-ask-\(UUID().uuidString)")
        let checks = OSAllocatedUnfairLock(initialState: 0)
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(50)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            let check = checks.withLock { $0 += 1; return $0 }
            return check < 7 ? [] : [DevinSubagent(id: "agent-1", isFinished: false, toolUseIds: [])]
        }
        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        _ = await waitUntil(timeout: 3) { checks.withLock { $0 } == 4 }

        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-2", input: Self.devinSubagentInput)
        let appeared = await waitUntil(timeout: 2) {
            SessionStore.shared.session(for: sessionKey)?.subagents.isEmpty == false
        }

        XCTAssertTrue(appeared)
    }

    func testRunningDevinSubagentReturnsWithItsDismissedSession() async {
        let expectedTitle = "Count txt files"
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-dismissed-\(UUID().uuidString)")
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(50)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            [DevinSubagent(id: "agent-1", isFinished: false, toolUseIds: [])]
        }
        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        let appeared = await waitUntil(timeout: 3) {
            SessionStore.shared.session(for: sessionKey)?.subagents.isEmpty == false
        }
        XCTAssertTrue(appeared, "precondition: the subagent is running")
        try? await Task.sleep(for: .milliseconds(100))

        NotchiStateMachine.shared.dismissSession(matchingStableId: sessionKey.stableId)
        sendDevin(.preToolUse, to: sessionKey, tool: "Read", toolUseId: "read-1")
        let session = SessionStore.shared.session(for: sessionKey)
        _ = await waitUntil(timeout: 2) { session?.subagents.isEmpty == false }

        XCTAssertEqual(session?.subagents["agent-1"]?.title, expectedTitle)
    }

    func testBackgroundDevinSubagentKeepsItsNameWhenItsParentStopsRightAway() async {
        let expectedTitle = "Count txt files"
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-quick-stop-\(UUID().uuidString)")
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(50)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            [DevinSubagent(id: "agent-1", isFinished: false, toolUseIds: [])]
        }

        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        sendDevin(.postToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput, spawnedAgentId: "agent-1")
        sendDevin(.stop, to: sessionKey)
        let session = SessionStore.shared.session(for: sessionKey)
        _ = await waitUntil(timeout: 2) { session?.subagents.isEmpty == false }

        XCTAssertEqual(session?.subagents["agent-1"]?.title, expectedTitle)
    }

    func testLateResultOfADevinSubagentThatAlreadyFinishedDoesNotShowItRunning() async {
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-late-result-\(UUID().uuidString)")
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(50)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            [DevinSubagent(id: "agent-1", isFinished: true, toolUseIds: [])]
        }
        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        let session = SessionStore.shared.session(for: sessionKey)
        let finished = await waitUntil(timeout: 3) { session?.feedSubagent(id: "agent-1")?.finishedAt != nil }
        XCTAssertTrue(finished, "precondition: the subagent finished")

        sendDevin(.postToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput, spawnedAgentId: "agent-1")

        XCTAssertEqual(session?.subagents.isEmpty, true)
    }

    func testDevinSubagentResultArrivingAfterChecksEndedDoesNotShowItRunning() async throws {
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-very-late-result-\(UUID().uuidString)")
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(10)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            [DevinSubagent(id: "agent-1", isFinished: true, toolUseIds: [])]
        }
        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        try await Task.sleep(for: .seconds(1))

        sendDevin(.postToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput, spawnedAgentId: "agent-1")

        XCTAssertEqual(SessionStore.shared.session(for: sessionKey)?.subagents.isEmpty, true)
    }

    func testDevinChecksPauseWhileASubagentIsQuietAndResumeOnItsSessionsNextEvent() async throws {
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-quiet-\(UUID().uuidString)")
        let checks = OSAllocatedUnfairLock(initialState: 0)
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(1)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            checks.withLock { $0 += 1 }
            return [DevinSubagent(id: "agent-1", isFinished: false, toolUseIds: [])]
        }
        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        try await Task.sleep(for: .seconds(1))
        let checksOncePaused = checks.withLock { $0 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(checks.withLock { $0 }, checksOncePaused)

        sendDevin(.preToolUse, to: sessionKey, tool: "Read", toolUseId: "read-1")
        let resumed = await waitUntil(timeout: 2) { checks.withLock { $0 } > checksOncePaused }

        XCTAssertTrue(resumed)
    }

    func testBackgroundDevinSubagentThatTookLongToStartAppearsWithItsName() async throws {
        let expectedTitle = "Count txt files"
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-slow-start-\(UUID().uuidString)")
        let hasStarted = OSAllocatedUnfairLock(initialState: false)
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(10)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            hasStarted.withLock { $0 } ? [DevinSubagent(id: "agent-1", isFinished: false, toolUseIds: [])] : []
        }
        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)
        // Long enough for the checks to end, as when Devin waits for an approval.
        try await Task.sleep(for: .seconds(1))

        hasStarted.withLock { $0 = true }
        sendDevin(.postToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput, spawnedAgentId: "agent-1")
        sendDevin(.stop, to: sessionKey)
        let session = SessionStore.shared.session(for: sessionKey)
        _ = await waitUntil(timeout: 2) { session?.subagents.isEmpty == false }

        XCTAssertEqual(session?.subagents["agent-1"]?.title, expectedTitle)
    }

    func testDevinChecksEndWithNoSubagentsRunningEvenWhileTheirSessionKeepsWorking() async throws {
        let expectedChecks = 5
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-busy-\(UUID().uuidString)")
        let checks = OSAllocatedUnfairLock(initialState: 0)
        NotchiStateMachine.shared.devinSubagentCheckInterval = .milliseconds(50)
        NotchiStateMachine.shared.readDevinSubagents = { _, _ in
            checks.withLock { $0 += 1 }
            return []
        }
        sendDevin(.preToolUse, to: sessionKey, tool: "Task", toolUseId: "run-1", input: Self.devinSubagentInput)

        for index in 0..<40 {
            sendDevin(.preToolUse, to: sessionKey, tool: "Read", toolUseId: "read-\(index)")
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(checks.withLock { $0 }, expectedChecks)
    }

    // The resolver runs at utility priority and can stall for seconds on a busy CI runner.
    private static let compactionRefreshTimeout: TimeInterval = 10
    private static let devinSubagentInput = ["description": AnyCodable("Count txt files"), "is_background": AnyCodable(true)]

    func testDevinPermissionRequestShowsWaiting() {
        let session = startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput)

        XCTAssertEqual(session?.task, .waiting)
    }

    func testDevinQuestionShowsItsTextOnACard() {
        let session = startDevinWait(.preToolUse, tool: "AskUserQuestion", input: Self.devinQuestionInput)

        XCTAssertEqual(session?.pendingQuestions.map(\.question), ["Red or blue?"])
    }

    func testAnsweredDevinQuestionShowsWorking() throws {
        let session = try XCTUnwrap(startDevinWait(.preToolUse, tool: "AskUserQuestion", input: Self.devinQuestionInput))

        sendDevin(.postToolUse, to: session.sessionKey, tool: "AskUserQuestion", toolUseId: Self.devinWaitToolUseId)

        XCTAssertEqual(session.task, .working)
    }

    func testApprovedDevinCommandShowsWorkingBeforeItFinishes() async {
        NotchiStateMachine.shared.readDevinWaitEnding = { _, _ in .approved }
        let session = startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput)

        _ = await waitUntil(timeout: 2) { session?.task != .waiting }

        XCTAssertEqual(session?.task, .working)
    }

    func testDeclinedDevinRequestShowsIdle() async {
        NotchiStateMachine.shared.readDevinWaitEnding = { _, _ in .declined }
        let session = startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput)

        _ = await waitUntil(timeout: 2) { session?.task != .waiting }

        XCTAssertEqual(session?.task, .idle)
    }

    func testDeclinedDevinRequestShowsAsFailedInTheActivityFeed() async {
        NotchiStateMachine.shared.readDevinWaitEnding = { _, _ in .declined }
        let session = startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput)

        _ = await waitUntil(timeout: 2) { session?.task != .waiting }

        XCTAssertEqual(session?.recentEvents.map(\.status), [.error])
    }

    func testUnansweredDevinRequestKeepsWaiting() async {
        let checks = OSAllocatedUnfairLock(initialState: 0)
        NotchiStateMachine.shared.readDevinWaitEnding = { _, _ in
            checks.withLock { $0 += 1 }
            return nil
        }
        let session = startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput)

        _ = await waitUntil(timeout: 2) { checks.withLock { $0 } >= 3 }

        XCTAssertEqual(session?.task, .waiting)
    }

    func testDevinsNextEventStopsTheChecksOnItsWait() async throws {
        let checks = OSAllocatedUnfairLock(initialState: 0)
        NotchiStateMachine.shared.readDevinWaitEnding = { _, _ in
            checks.withLock { $0 += 1 }
            return nil
        }
        let session = try XCTUnwrap(startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput))
        _ = await waitUntil(timeout: 2) { checks.withLock { $0 } >= 1 }

        sendDevin(.postToolUse, to: session.sessionKey, tool: "Bash", toolUseId: Self.devinWaitToolUseId)
        // A check already under way when the event arrives may still land.
        try await Task.sleep(for: .milliseconds(60))
        let checksOnceItEnded = checks.withLock { $0 }
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(checks.withLock { $0 }, checksOnceItEnded)
    }

    func testCancellingADevinCardFromTheNotchKeepsItWaiting() throws {
        let session = try XCTUnwrap(startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput))

        SessionStore.shared.cancelPendingQuestion(in: session.sessionKey)

        XCTAssertEqual(session.task, .waiting)
    }

    // Devin reports a subagent's tool calls as if its parent made them.
    func testDevinSubagentsToolCallLeavesItsParentWaiting() throws {
        let session = try XCTUnwrap(startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput))

        sendDevin(.preToolUse, to: session.sessionKey, tool: "Glob", toolUseId: "subagent-call")
        sendDevin(.postToolUse, to: session.sessionKey, tool: "Glob", toolUseId: "subagent-call")

        XCTAssertEqual(session.task, .waiting)
    }

    func testRequestDeclinedAfterADevinSubagentsToolCallShowsIdle() async throws {
        let isDeclined = OSAllocatedUnfairLock(initialState: false)
        NotchiStateMachine.shared.readDevinWaitEnding = { _, _ in isDeclined.withLock { $0 } ? .declined : nil }
        let session = try XCTUnwrap(startDevinWait(.permissionRequest, tool: "Bash", input: Self.devinCommandInput))
        sendDevin(.postToolUse, to: session.sessionKey, tool: "Glob", toolUseId: "subagent-call")

        isDeclined.withLock { $0 = true }
        _ = await waitUntil(timeout: 2) { session.task == .idle }

        XCTAssertEqual(session.task, .idle)
    }

    func testDevinPermissionCheckWatchesItsProcess() async {
        let watched = await approvalProcessIdWhileDevinWaits(withSubagentRunning: false)

        XCTAssertEqual(watched, Self.devinProcessId)
    }

    /// The subagent's own commands would look like the approved one starting.
    func testDevinPermissionCheckSkipsItsProcessWhileASubagentRuns() async {
        let watched = await approvalProcessIdWhileDevinWaits(withSubagentRunning: true)

        XCTAssertNil(watched)
    }

    private func approvalProcessIdWhileDevinWaits(withSubagentRunning hasSubagent: Bool) async -> Int? {
        let waits = OSAllocatedUnfairLock(initialState: [DevinWait]())
        NotchiStateMachine.shared.devinWaitCheckInterval = .milliseconds(20)
        NotchiStateMachine.shared.readDevinWaitEnding = { wait, _ in
            waits.withLock { $0.append(wait) }
            return nil
        }
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-process-\(UUID().uuidString)")
        sendDevin(.userPromptSubmitted, to: sessionKey, processId: Self.devinProcessId)
        if hasSubagent {
            SessionStore.shared.session(for: sessionKey)?.startSubagent(id: "agent-1", type: nil)
        }
        sendDevin(.permissionRequest, to: sessionKey, tool: "Bash", toolUseId: Self.devinWaitToolUseId, input: Self.devinCommandInput)
        let checked = await waitUntil(timeout: 2) { waits.withLock { !$0.isEmpty } }
        XCTAssertTrue(checked, "precondition: the wait was checked")
        return waits.withLock { $0.first?.approvalProcessId }
    }

    /// The test's own process, so the process monitor doesn't end the session.
    private static let devinProcessId = Int(getpid())
    private static let devinWaitToolUseId = "asked-call"
    private static let devinCommandInput = ["command": AnyCodable("touch hello.txt")]
    private static let devinQuestionInput = [
        "questions": AnyCodable([["question": "Red or blue?", "header": "Color", "options": [["label": "Red", "description": ""]]]]),
    ]

    /// Sends what Devin sends when it needs the user: the tool call, then, for a permission, the request.
    private func startDevinWait(
        _ event: NormalizedAgentEvent,
        tool: String,
        input: [String: AnyCodable]
    ) -> SessionData? {
        NotchiStateMachine.shared.devinWaitCheckInterval = .milliseconds(20)
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: "devin-wait-\(UUID().uuidString)")
        sendDevin(.preToolUse, to: sessionKey, tool: tool, toolUseId: Self.devinWaitToolUseId, input: input)
        if event == .permissionRequest {
            sendDevin(.permissionRequest, to: sessionKey, tool: tool, toolUseId: Self.devinWaitToolUseId, input: input)
        }
        return SessionStore.shared.session(for: sessionKey)
    }

    private func sendDevin(
        _ event: NormalizedAgentEvent,
        to sessionKey: ProviderSessionKey,
        tool: String? = nil,
        toolUseId: String? = nil,
        input: [String: AnyCodable]? = nil,
        spawnedAgentId: String? = nil,
        processId: Int? = nil
    ) {
        NotchiStateMachine.shared.handleEvent(HookEvent(
            provider: .devin,
            rawSessionId: sessionKey.rawSessionId,
            transcriptPath: nil,
            cwd: "/tmp",
            event: event,
            status: event == .stop ? "waiting_for_input" : "running_tool",
            tool: tool,
            toolInput: input,
            toolUseId: toolUseId,
            devinProcessId: processId,
            spawnedAgentId: spawnedAgentId
        ))
    }

    func testInterruptClearsTheSessionsSubagents() {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "interrupt-subagents-\(UUID().uuidString)"
        let session = makeInteractiveSession(sessionId: sessionId)
        session.startSubagent(id: "agent-1", type: "Explore")

        stateMachine.reconcileFileSyncResult(
            ParseResult(messages: [], interrupted: true),
            for: session.sessionKey,
            hasActiveWatcher: true
        )

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testInterruptClearsSubagentsWhileTheParentWaitsOnACard() {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "interrupt-waiting-\(UUID().uuidString)"
        let session = makeInteractiveSession(sessionId: sessionId)
        session.startSubagent(id: "agent-1", type: "general-purpose")
        session.updateTask(.waiting)

        stateMachine.reconcileFileSyncResult(
            ParseResult(messages: [], interrupted: true),
            for: session.sessionKey,
            hasActiveWatcher: true
        )

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testPendingPermissionRequestSurvivesFileSyncReconcile() async throws {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "permission-wait-\(UUID().uuidString)"
        let session = makeInteractiveSession(sessionId: sessionId)

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input"
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertFalse(session.pendingQuestions.isEmpty)

        try await Task.sleep(nanoseconds: 2_200_000_000)

        let result = ParseResult(messages: [], interrupted: false)
        stateMachine.reconcileFileSyncResult(result, for: session.sessionKey, hasActiveWatcher: true)

        XCTAssertEqual(session.task, .waiting)
        XCTAssertFalse(session.pendingQuestions.isEmpty)
    }

    func testDevinStopRecordsHookProvidedReply() {
        let sessionId = "devin-reply-\(UUID().uuidString)"
        let reply = "The directory contains:\n- `hooks.log`"

        NotchiStateMachine.shared.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .devin,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "run ls"
        ))
        NotchiStateMachine.shared.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .devin,
            event: .stop,
            status: "waiting_for_input",
            lastAssistantMessage: reply
        ))

        let session = SessionStore.shared.session(for: ProviderSessionKey(provider: .devin, rawSessionId: sessionId))
        XCTAssertEqual(session?.recentAssistantMessages.map(\.text), [reply])
    }

    func testDevinStopWithBlankReplyRecordsNoAssistantMessage() {
        let sessionId = "devin-blank-reply-\(UUID().uuidString)"

        NotchiStateMachine.shared.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .devin,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "run ls"
        ))
        NotchiStateMachine.shared.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .devin,
            event: .stop,
            status: "waiting_for_input",
            lastAssistantMessage: "  \n "
        ))

        let session = SessionStore.shared.session(for: ProviderSessionKey(provider: .devin, rawSessionId: sessionId))
        XCTAssertEqual(session?.recentAssistantMessages.count, 0)
    }

    func testSessionStartForwardsToClaudeUsageHandler() {
        let stateMachine = NotchiStateMachine.shared
        var receivedTriggers: [ClaudeUsageResumeTrigger] = []
        stateMachine.handleClaudeUsageResumeTrigger = { trigger in
            receivedTriggers.append(trigger)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: "session-start-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "processing"
        ))

        XCTAssertEqual(receivedTriggers, [.sessionStart])
    }

    func testInteractiveUserPromptSubmitForwardsToClaudeUsageHandler() {
        let stateMachine = NotchiStateMachine.shared
        var receivedTriggers: [ClaudeUsageResumeTrigger] = []
        stateMachine.handleClaudeUsageResumeTrigger = { trigger in
            receivedTriggers.append(trigger)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: "prompt-submit-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        XCTAssertEqual(receivedTriggers, [.userPromptSubmit])
    }

    func testLocalSlashUserPromptSubmitDoesNotForwardToClaudeUsageHandler() {
        let stateMachine = NotchiStateMachine.shared
        var receivedTriggers: [ClaudeUsageResumeTrigger] = []
        stateMachine.handleClaudeUsageResumeTrigger = { trigger in
            receivedTriggers.append(trigger)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: "local-prompt-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "/help"
        ))

        XCTAssertTrue(receivedTriggers.isEmpty)
    }

    func testNonInteractiveUserPromptSubmitDoesNotForwardToClaudeUsageHandler() {
        let stateMachine = NotchiStateMachine.shared
        var receivedTriggers: [ClaudeUsageResumeTrigger] = []
        stateMachine.handleClaudeUsageResumeTrigger = { trigger in
            receivedTriggers.append(trigger)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: "noninteractive-prompt-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello",
            interactive: false
        ))

        XCTAssertTrue(receivedTriggers.isEmpty)
    }

    func testAgentHookEnvelopeAllowsMissingTranscriptPathForStaleHooks() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "session_id": "stale-hook",
            "cwd": "/tmp",
            "event": "SessionStart",
            "status": "waiting_for_input",
        ])

        let event = try JSONDecoder().decode(AgentHookEnvelope.self, from: data)

        XCTAssertNil(event.transcriptPath)
        XCTAssertEqual(event.sessionId, "stale-hook")
        XCTAssertEqual(event.provider, .claude)
    }

    func testCodexPromptSubmitDoesNotForwardToClaudeUsageHandler() {
        let stateMachine = NotchiStateMachine.shared
        var receivedTriggers: [ClaudeUsageResumeTrigger] = []
        stateMachine.handleClaudeUsageResumeTrigger = { trigger in
            receivedTriggers.append(trigger)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: "codex-prompt-\(UUID().uuidString)",
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        XCTAssertTrue(receivedTriggers.isEmpty)
    }

    func testCodexSessionStartDoesNotCreateVisibleSession() {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "codex-start-\(UUID().uuidString)"

        // Intentionally omit transcriptPath so this covers the blank-session
        // case without starting a watcher as a side effect.
        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .sessionStarted,
            status: "processing"
        ))

        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)
        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
        XCTAssertEqual(SessionStore.shared.activeSessionCount, 0)
    }

    func testCodexVisibleSessionPreservesOriginalSessionStartTime() async throws {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "codex-visible-start-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .sessionStarted,
            status: "processing"
        ))

        try await Task.sleep(nanoseconds: 200_000_000)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        guard let session = SessionStore.shared.session(for: sessionKey),
              let promptSubmitTime = session.promptSubmitTime else {
            return XCTFail("Expected visible Codex session after first real event")
        }

        XCTAssertGreaterThanOrEqual(promptSubmitTime.timeIntervalSince(session.sessionStartTime), 0.15)
    }

    func testClaudeSessionStartDoesNotCreateVisibleSession() {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "claude-start-\(UUID().uuidString)"

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            event: .sessionStarted,
            status: "processing"
        ))

        let sessionKey = ProviderSessionKey(provider: .claude, rawSessionId: sessionId)
        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
        XCTAssertEqual(SessionStore.shared.activeSessionCount, 0)
    }

    func testClaudeVisibleSessionPreservesOriginalSessionStartTime() async throws {
        let stateMachine = NotchiStateMachine.shared
        let sessionId = "claude-visible-start-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .claude, rawSessionId: sessionId)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            event: .sessionStarted,
            status: "processing"
        ))

        try await Task.sleep(nanoseconds: 200_000_000)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        guard let session = SessionStore.shared.session(for: sessionKey),
              let promptSubmitTime = session.promptSubmitTime else {
            return XCTFail("Expected visible Claude session after first real event")
        }

        XCTAssertGreaterThanOrEqual(promptSubmitTime.timeIntervalSince(session.sessionStartTime), 0.15)
    }

    func testStaleCodexSessionStartTimesAreTrimmedOnNextEvent() {
        let stateMachine = NotchiStateMachine.shared
        let staleKey = ProviderSessionKey(provider: .codex, rawSessionId: "stale-\(UUID().uuidString)")

        stateMachine.setPendingSessionStartTimeForTesting(
            Date(timeIntervalSinceNow: -11 * 60),
            sessionKey: staleKey
        )

        stateMachine.handleEvent(makeEvent(
            sessionId: "claude-event-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "processing"
        ))

        XCTAssertNil(stateMachine.pendingSessionStartTimeForTesting(sessionKey: staleKey))
    }

    func testApplyingParsedCodexSessionEventsRecordsBashActivity() {
        let stateMachine = NotchiStateMachine.shared
        let session = SessionStore.shared.process(makeEvent(
            sessionId: "codex-events-\(UUID().uuidString)",
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        stateMachine.applyParsedSessionEvents([
            ParsedSessionEvent(
                id: "tool-start",
                event: .preToolUse,
                status: "running_tool",
                tool: "Bash",
                toolInput: ["command": AnyCodable("pwd")],
                toolUseId: "call-123"
            ),
            ParsedSessionEvent(
                id: "tool-end",
                event: .postToolUse,
                status: "processing",
                tool: "Bash",
                toolInput: nil,
                toolUseId: "call-123"
            ),
        ], for: session.sessionKey)

        XCTAssertEqual(session.recentEvents.count, 1)
        XCTAssertEqual(session.recentEvents.first?.tool, "Bash")
        XCTAssertEqual(session.recentEvents.first?.description, "pwd")
        XCTAssertEqual(session.recentEvents.first?.status, .success)
    }

    func testCodexCLISessionEndsAfterProcessMisses() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.isProcessAlive = { _ in false }
        let sessionId = "codex-cli-exit-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello",
            codexProcessId: 12345,
            codexOrigin: .cli
        ))

        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
    }

    func testClaudeSessionEndsAfterProcessMisses() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.isProcessAlive = { _ in false }
        let sessionId = "claude-exit-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .claude, rawSessionId: sessionId)

        stateMachine.handleEvent(HookEvent(
            rawSessionId: sessionId,
            transcriptPath: nil,
            cwd: "/tmp",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello",
            interactive: true,
            claudeProcessId: 12345
        ))

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
    }

    func testDevinSessionEndsAfterProcessMisses() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.isProcessAlive = { _ in false }
        let sessionId = "devin-exit-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .devin, rawSessionId: sessionId)

        stateMachine.handleEvent(HookEvent(
            provider: .devin,
            rawSessionId: sessionId,
            transcriptPath: nil,
            cwd: "/tmp",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello",
            interactive: true,
            devinProcessId: 12345
        ))

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
    }

    func testClaudeSessionWithoutProcessIdIsNotRemovedByProcessMonitor() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.isProcessAlive = { _ in false }
        let sessionId = "claude-no-pid-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .claude, rawSessionId: sessionId)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        stateMachine.reconcileProcessLivenessForTesting()
        stateMachine.reconcileProcessLivenessForTesting()

        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))
    }

    func testCodexDesktopSessionIsNotRemovedByProcessMonitor() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.isProcessAlive = { _ in false }
        let sessionId = "codex-desktop-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello",
            codexProcessId: 12345,
            codexOrigin: .desktop
        ))

        stateMachine.reconcileProcessLivenessForTesting()
        stateMachine.reconcileProcessLivenessForTesting()

        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))
    }

    func testCodexDesktopSessionHostedByKnownAppEndsAfterProcessMisses() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.isProcessAlive = { _ in false }
        SessionStore.shared.setHostBundleIdentifierResolverForTesting { _ in "com.t3tools.t3code" }
        defer { SessionStore.shared.resetHostBundleIdentifierResolverForTesting() }
        let sessionId = "codex-hosted-exit-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello",
            codexProcessId: 12345,
            codexOrigin: .desktop
        ))

        XCTAssertEqual(SessionStore.shared.session(for: sessionKey)?.hostBundleIdentifier, "com.t3tools.t3code")

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))

        stateMachine.reconcileProcessLivenessForTesting()
        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
    }

    func testArchivedCodexThreadRemovesSessionOnMetadataReconcile() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        let sessionId = "codex-archived-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)
        SessionStore.shared.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Archived chat", archived: true)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/archived-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))

        stateMachine.reconcileCodexThreadMetadataForTesting()

        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
        XCTAssertEqual(SessionStore.shared.activeSessionCount, 0)
    }

    func testDeletedCodexThreadRemovesSessionOnMetadataReconcile() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        let sessionId = "codex-deleted-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)
        SessionStore.shared.setCodexTranscriptExistsForTesting { _ in true }
        SessionStore.shared.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Deleted chat", archived: false)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/deleted-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        stateMachine.reconcileCodexThreadMetadataForTesting()
        XCTAssertNotNil(SessionStore.shared.session(for: sessionKey))

        SessionStore.shared.setCodexMetadataResolverForTesting { _ in nil }
        SessionStore.shared.setCodexTranscriptExistsForTesting { _ in false }
        stateMachine.reconcileCodexThreadMetadataForTesting()

        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
    }

    func testCodexThreadMetadataReconcileRefreshesTitleAndRemovesArchivedSession() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        let sessionId = "codex-archive-refresh-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)
        let transcriptPath = "/tmp/archive-refresh-rollout.jsonl"
        SessionStore.shared.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Initial title", archived: false)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        XCTAssertNil(SessionStore.shared.session(for: sessionKey)?.codexTitle)

        stateMachine.reconcileCodexThreadMetadataForTesting()

        XCTAssertEqual(SessionStore.shared.session(for: sessionKey)?.codexTitle, "Initial title")

        SessionStore.shared.setCodexMetadataResolverForTesting { path in
            path == transcriptPath
                ? CodexThreadMetadata(title: "Archived title", archived: true)
                : nil
        }

        stateMachine.reconcileCodexThreadMetadataForTesting()

        XCTAssertNil(SessionStore.shared.session(for: sessionKey))
    }

    func testLastCodexSessionEndTriggersCodexUsageRefresh() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        var endedHookCalls = 0
        stateMachine.onCodexSessionsEnded = { endedHookCalls += 1 }
        defer {
            stateMachine.resetTestingHooks()
            CodexUsageService.shared.clear()
        }
        let sessionId = "codex-end-refresh-usage-\(UUID().uuidString)"
        let transcriptPath = "/tmp/codex-end-refresh-usage.jsonl"

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        CodexUsageService.shared.currentUsage = QuotaPeriod(
            utilization: 15,
            resetDate: Date(timeIntervalSinceNow: 300)
        )

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .sessionEnded,
            status: "ended"
        ))

        XCTAssertEqual(endedHookCalls, 1)
        XCTAssertEqual(CodexUsageService.shared.currentUsage?.usagePercentage, 15)
    }

    func testDismissingASessionStopsItsTranscriptWatcher() throws {
        let stateMachine = NotchiStateMachine.shared
        let transcriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dismiss-\(UUID().uuidString).jsonl")
        try Data().write(to: transcriptURL)
        defer { try? FileManager.default.removeItem(at: transcriptURL) }
        let event = makeEvent(
            sessionId: "dismiss-\(UUID().uuidString)",
            transcriptPath: transcriptURL.path,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        )
        stateMachine.handleEvent(event)
        let session = try XCTUnwrap(SessionStore.shared.session(for: event.sessionKey))
        XCTAssertTrue(stateMachine.hasFileWatcherForTesting(sessionKey: event.sessionKey), "precondition: prompt starts a watcher")

        stateMachine.dismissSession(matchingStableId: session.id)

        XCTAssertFalse(stateMachine.hasFileWatcherForTesting(sessionKey: event.sessionKey))
    }

    func testSessionRevivedAfterDismissalWatchesItsTranscriptAgain() throws {
        let stateMachine = NotchiStateMachine.shared
        let transcriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dismiss-rewatch-\(UUID().uuidString).jsonl")
        try Data().write(to: transcriptURL)
        defer { try? FileManager.default.removeItem(at: transcriptURL) }
        let prompt = makeEvent(
            sessionId: "dismiss-rewatch-\(UUID().uuidString)",
            transcriptPath: transcriptURL.path,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        )
        stateMachine.handleEvent(prompt)
        let session = try XCTUnwrap(SessionStore.shared.session(for: prompt.sessionKey))
        stateMachine.dismissSession(matchingStableId: session.id)
        XCTAssertFalse(stateMachine.hasFileWatcherForTesting(sessionKey: prompt.sessionKey), "precondition: dismissal stops the watcher")

        stateMachine.handleEvent(makeEvent(
            sessionId: prompt.sessionKey.rawSessionId,
            transcriptPath: transcriptURL.path,
            event: .postToolUse,
            status: "processing"
        ))

        XCTAssertTrue(stateMachine.hasFileWatcherForTesting(sessionKey: prompt.sessionKey))
    }

    func testSessionRevivedAfterDismissalShowsOnlyRepliesWrittenSince() async throws {
        let stateMachine = NotchiStateMachine.shared
        let transcriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dismiss-revive-\(UUID().uuidString).jsonl")
        func replyLine(_ uuid: String, _ text: String) -> String {
            #"{"type":"assistant","uuid":"\#(uuid)","timestamp":"2026-04-07T09:50:04.954Z","message":{"model":"claude-opus-4-6","role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"# + "\n"
        }
        try Data(replyLine("old", "Old reply").utf8).write(to: transcriptURL)
        defer { try? FileManager.default.removeItem(at: transcriptURL) }
        let prompt = makeEvent(
            sessionId: "dismiss-revive-\(UUID().uuidString)",
            transcriptPath: transcriptURL.path,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        )
        stateMachine.handleEvent(prompt)
        await ConversationParser.shared.markCurrentPosition(sessionKey: prompt.sessionKey, transcriptPath: transcriptURL.path)
        let session = try XCTUnwrap(SessionStore.shared.session(for: prompt.sessionKey))

        // The agent keeps working after the user dismisses its card, so its next event revives the session.
        stateMachine.dismissSession(matchingStableId: session.id)
        try await Task.sleep(for: .milliseconds(100))
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: transcriptURL.path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(replyLine("new", "New reply").utf8))
        try handle.close()
        stateMachine.handleEvent(makeEvent(
            sessionId: prompt.sessionKey.rawSessionId,
            transcriptPath: transcriptURL.path,
            event: .postToolUse,
            status: "processing"
        ))
        let revived = try XCTUnwrap(SessionStore.shared.session(for: prompt.sessionKey))
        _ = await waitUntil(timeout: 2) { !revived.recentAssistantMessages.isEmpty }

        XCTAssertEqual(revived.recentAssistantMessages.map(\.text), ["New reply"])
    }

    func testClaudeEventsWithoutCodexSessionsNeverTriggerCodexUsageRefresh() {
        let stateMachine = NotchiStateMachine.shared
        var endedHookCalls = 0
        stateMachine.onCodexSessionsEnded = { endedHookCalls += 1 }
        let sessionId = "claude-only-\(UUID().uuidString)"

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        stateMachine.handleEvent(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))

        XCTAssertEqual(endedHookCalls, 0)
    }

    func testCodexCompactionRefreshDelayUsesDebounceWhenNoRecentRefresh() {
        XCTAssertEqual(
            NotchiStateMachine.codexCompactionRefreshDelay(sinceLastRefresh: nil),
            .milliseconds(150)
        )
        XCTAssertEqual(
            NotchiStateMachine.codexCompactionRefreshDelay(sinceLastRefresh: .seconds(3)),
            .milliseconds(150)
        )
    }

    func testCodexCompactionRefreshDelayEnforcesMinimumIntervalAfterRecentRefresh() {
        XCTAssertEqual(
            NotchiStateMachine.codexCompactionRefreshDelay(sinceLastRefresh: .zero),
            .seconds(2)
        )
        XCTAssertEqual(
            NotchiStateMachine.codexCompactionRefreshDelay(sinceLastRefresh: .milliseconds(500)),
            .milliseconds(1500)
        )
        XCTAssertEqual(
            NotchiStateMachine.codexCompactionRefreshDelay(sinceLastRefresh: .milliseconds(1900)),
            .milliseconds(150)
        )
    }

    func testTranscriptWriteBurstCoalescesIntoSingleCompactionRefresh() async throws {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        let resolverCalls = OSAllocatedUnfairLock(initialState: 0)
        SessionStore.shared.setCodexCompactionSignalResolverForTesting { _ in
            resolverCalls.withLock { $0 += 1 }
            return [:]
        }
        let sessionId = "codex-write-burst-\(UUID().uuidString)"
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/write-burst-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        for _ in 0..<8 {
            stateMachine.requestCodexCompactionSignalRefreshForTesting()
            try await Task.sleep(for: .milliseconds(60))
        }

        XCTAssertEqual(resolverCalls.withLock { $0 }, 1)
    }

    func testCompactionRefreshCanRunAgainAfterPreviousCycleCompletes() async throws {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        let resolverCalls = OSAllocatedUnfairLock(initialState: 0)
        SessionStore.shared.setCodexCompactionSignalResolverForTesting { _ in
            resolverCalls.withLock { $0 += 1 }
            return [:]
        }
        let sessionId = "codex-second-cycle-\(UUID().uuidString)"
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/second-cycle-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        stateMachine.requestCodexCompactionSignalRefreshForTesting()
        let firstCycleRan = await waitUntil(timeout: Self.compactionRefreshTimeout) { resolverCalls.withLock { $0 } == 1 }
        XCTAssertTrue(firstCycleRan)

        stateMachine.requestCodexCompactionSignalRefreshForTesting()
        let secondCycleRan = await waitUntil(timeout: Self.compactionRefreshTimeout) { resolverCalls.withLock { $0 } == 2 }

        XCTAssertTrue(secondCycleRan)
        XCTAssertEqual(resolverCalls.withLock { $0 }, 2)
    }

    func testCodexThreadMetadataMonitorPollsAtIdleIntervalAfterCodexStop() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        let expectedIdleInterval: Duration = .seconds(45)
        let sessionId = "codex-idle-monitor-\(UUID().uuidString)"
        let transcriptPath = "/tmp/codex-idle-monitor.jsonl"

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .stop,
            status: "waiting_for_input"
        ))

        XCTAssertEqual(stateMachine.codexThreadMetadataMonitorIntervalForTesting, expectedIdleInterval)
    }

    func testCodexThreadMetadataMonitorReturnsToActiveIntervalOnNextCodexPrompt() {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setCodexThreadMetadataAutoRefreshEnabledForTesting(false)
        let expectedActiveInterval: Duration = .seconds(5)
        let sessionId = "codex-active-monitor-\(UUID().uuidString)"
        let transcriptPath = "/tmp/codex-active-monitor.jsonl"
        let prompt = makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        )

        stateMachine.handleEvent(prompt)
        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .stop,
            status: "waiting_for_input"
        ))
        stateMachine.handleEvent(prompt)

        XCTAssertEqual(stateMachine.codexThreadMetadataMonitorIntervalForTesting, expectedActiveInterval)
    }

    func testCodexStopRefreshesThreadTitleBeforeTheNextIdlePoll() async {
        let stateMachine = NotchiStateMachine.shared
        let expectedTitle = "Renamed after the reply"
        let sessionId = "codex-stop-title-\(UUID().uuidString)"
        let sessionKey = ProviderSessionKey(provider: .codex, rawSessionId: sessionId)
        let transcriptPath = "/tmp/codex-stop-title.jsonl"
        SessionStore.shared.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "First title", archived: false)
        }

        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        let resolvedFirstTitle = await waitUntil(timeout: 2) {
            SessionStore.shared.session(for: sessionKey)?.codexTitle == "First title"
        }
        XCTAssertTrue(resolvedFirstTitle, "precondition: the first event resolves the thread")

        SessionStore.shared.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: expectedTitle, archived: false)
        }
        stateMachine.handleEvent(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: transcriptPath,
            event: .stop,
            status: "waiting_for_input"
        ))
        _ = await waitUntil(timeout: 2) {
            SessionStore.shared.session(for: sessionKey)?.codexTitle == expectedTitle
        }

        XCTAssertEqual(SessionStore.shared.session(for: sessionKey)?.codexTitle, expectedTitle)
    }

    func testEmotionDecayTimerStopsOnceEveryScoreHasDecayed() async throws {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.setEmotionDecayIntervalForTesting(.milliseconds(5))
        stateMachine.analyzeEmotion = { _ in (emotion: "happy", intensity: 1.0) }
        let session = makeInteractiveSession(sessionId: "decay-idle-\(UUID().uuidString)")
        stateMachine.handleEvent(makeEvent(
            sessionId: session.rawSessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "thanks, great job"
        ))
        let recorded = await waitUntil(timeout: 2) { session.emotionState.scores[.happy, default: 0] > 0 }
        XCTAssertTrue(recorded, "precondition: the prompt records a score")

        _ = await waitUntil(timeout: 5) { !stateMachine.isEmotionDecayTimerRunningForTesting }

        XCTAssertFalse(stateMachine.isEmotionDecayTimerRunningForTesting)
    }

    func testRecordedEmotionStartsTheIdleDecayTimer() async throws {
        let stateMachine = NotchiStateMachine.shared
        stateMachine.analyzeEmotion = { _ in (emotion: "sad", intensity: 1.0) }
        XCTAssertFalse(stateMachine.isEmotionDecayTimerRunningForTesting, "precondition: nothing to decay")
        let session = makeInteractiveSession(sessionId: "decay-restart-\(UUID().uuidString)")

        stateMachine.handleEvent(makeEvent(
            sessionId: session.rawSessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "this is still broken"
        ))
        _ = await waitUntil(timeout: 2) { session.emotionState.scores[.sad, default: 0] > 0 }

        XCTAssertTrue(stateMachine.isEmotionDecayTimerRunningForTesting)
    }

    func testLocalSlashCommandPromptIsNotAnalyzed() async {
        let expectedAnalyzedPrompts = ["hello"]
        let stateMachine = NotchiStateMachine.shared
        var analyzedPrompts: [String] = []
        stateMachine.analyzeEmotion = { prompt in
            analyzedPrompts.append(prompt)
            return nil
        }
        let session = makeInteractiveSession(sessionId: "emotion-slash-\(UUID().uuidString)")

        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "/clear"))
        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "hello"))
        _ = await waitUntil(timeout: 2) { analyzedPrompts.contains("hello") }

        XCTAssertEqual(analyzedPrompts, expectedAnalyzedPrompts)
    }

    func testBlankPromptIsNotAnalyzed() async {
        let expectedAnalyzedPrompts = ["hello"]
        let stateMachine = NotchiStateMachine.shared
        var analyzedPrompts: [String] = []
        stateMachine.analyzeEmotion = { prompt in
            analyzedPrompts.append(prompt)
            return nil
        }
        let session = makeInteractiveSession(sessionId: "emotion-blank-\(UUID().uuidString)")

        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: " \n "))
        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "hello"))
        _ = await waitUntil(timeout: 2) { analyzedPrompts.contains("hello") }

        XCTAssertEqual(analyzedPrompts, expectedAnalyzedPrompts)
    }

    func testLateAnalysisOfAnEarlierPromptDoesNotRecordItsEmotion() async throws {
        let expectedHappyScore = 0.0
        let stateMachine = NotchiStateMachine.shared
        var releaseFirstAnalysis: CheckedContinuation<Void, Never>?
        stateMachine.analyzeEmotion = { prompt in
            guard prompt == "first" else { return (emotion: "sad", intensity: 1.0) }
            await withCheckedContinuation { releaseFirstAnalysis = $0 }
            return (emotion: "happy", intensity: 1.0)
        }
        let session = makeInteractiveSession(sessionId: "emotion-cancel-\(UUID().uuidString)")

        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "first"))
        let firstStarted = await waitUntil(timeout: 2) { releaseFirstAnalysis != nil }
        XCTAssertTrue(firstStarted, "precondition: the first analysis is in flight")
        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "second"))
        let secondRecorded = await waitUntil(timeout: 2) { session.emotionState.scores[.sad, default: 0] > 0 }
        XCTAssertTrue(secondRecorded, "precondition: the second prompt's emotion is recorded")
        releaseFirstAnalysis?.resume()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(session.emotionState.scores[.happy], expectedHappyScore)
    }

    func testSkippedPromptStillDropsTheEarlierPromptsLateEmotion() async throws {
        let expectedHappyScore = 0.0
        let stateMachine = NotchiStateMachine.shared
        var releaseFirstAnalysis: CheckedContinuation<Void, Never>?
        stateMachine.analyzeEmotion = { _ in
            await withCheckedContinuation { releaseFirstAnalysis = $0 }
            return (emotion: "happy", intensity: 1.0)
        }
        let session = makeInteractiveSession(sessionId: "emotion-skip-cancel-\(UUID().uuidString)")

        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "first"))
        let firstStarted = await waitUntil(timeout: 2) { releaseFirstAnalysis != nil }
        XCTAssertTrue(firstStarted, "precondition: the first analysis is in flight")
        // A newer prompt that isn't analyzed itself still starts a new turn.
        stateMachine.handleEvent(makeEvent(sessionId: session.rawSessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "/clear"))
        releaseFirstAnalysis?.resume()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(session.emotionState.scores[.happy, default: 0], expectedHappyScore)
    }

    private func waitUntil(timeout: TimeInterval, condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func makeInteractiveSession(sessionId: String) -> SessionData {
        SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
    }

    private func makeAssistantMessage() -> AssistantMessage {
        AssistantMessage(id: UUID().uuidString, text: "Still working", timestamp: Date())
    }

    private func makeEvent(
        sessionId: String,
        provider: AgentProvider = .claude,
        transcriptPath: String? = nil,
        event: NormalizedAgentEvent,
        status: String,
        userPrompt: String? = nil,
        interactive: Bool = true,
        codexProcessId: Int? = nil,
        codexOrigin: CodexOrigin? = nil,
        lastAssistantMessage: String? = nil
    ) -> HookEvent {
        HookEvent(
            provider: provider,
            rawSessionId: sessionId,
            transcriptPath: transcriptPath,
            cwd: "/tmp",
            event: event,
            status: status,
            tool: nil,
            toolInput: nil,
            toolUseId: nil,
            userPrompt: userPrompt,
            permissionMode: nil,
            interactive: interactive,
            codexProcessId: codexProcessId,
            codexOrigin: codexOrigin,
            lastAssistantMessage: lastAssistantMessage
        )
    }
}
