import XCTest
@testable import notchi

private enum T3Fixture {
    static let parentThreadId = "f54ed277-26c9-4c11-a74e-1427f4f247f0"
    static let delegateThreadA = "thread:delegated-task:command%3Amcp%3A868d6e81%3Adelegate-task%3A3332b8b7"
    static let delegateThreadB = "thread:delegated-task:command%3Amcp%3A868d6e81%3Adelegate-task%3A615870a1"
    static let parentName = "Greptile Wrapped"
    static let delegateTitleA = "Wrapped review A: 3D room and render loop"
    static let delegateTitleB = "Wrapped review B: screens, data, generator, scripts"
    static let delegationA = T3Delegation(parentThreadId: parentThreadId, parentName: parentName, title: delegateTitleA)
    static let delegationB = T3Delegation(parentThreadId: parentThreadId, parentName: parentName, title: delegateTitleB)
    static let delegations = [delegateThreadA: delegationA, delegateThreadB: delegationB]
    static let waitingParentId = "t3-waiting-parent:\(parentThreadId)"
    static let stopNoteAlone = "Note: Stop on this thread also stopped these delegated tasks before they finished. "
        + "They will not report back on their own, so check them with task_status and start again what you still need:\n"
        + "- Notchi mini sprite test E (task node:delegated-task:1)"
    static let promptAfterStopNote = "sorry open the subagents again"
    static let stopNotePrompt = stopNoteAlone + "\n\nUser message:\n" + promptAfterStopNote
    static let promptMentioningUserMessage = "why does the log say\n\nUser message:\nhello"
}

@MainActor
final class T3DelegationTests: XCTestCase {
    /// The lookup runs at low priority, so a busy machine can hold it back for half a minute.
    private static let lookupTimeout: TimeInterval = 60

    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders and T3 Code's database.
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        SessionStore.shared.setClaudeSessionNameBySessionIdResolverForTesting { _, _ in nil }
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
        SessionStore.shared.setT3DelegationResolverForTesting { _ in nil }
    }

    override func tearDown() async throws {
        let sessionKeys = Array(SessionStore.shared.sessions.keys)
        sessionKeys.forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        try await super.tearDown()
    }

    // MARK: - List grouping

    func testDelegatesAreListedUnderTheirRunningParent() {
        let other = makeSession("other", threadId: nil)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateB = makeSession("delegate-b", threadId: T3Fixture.delegateThreadB)

        let entries = SessionListEntry.entries(
            sessions: [delegateA, other, parent, delegateB],
            delegations: T3Fixture.delegations
        )

        XCTAssertEqual(entries.map(describe), [
            "claude:other",
            "claude:parent",
            "delegate claude:delegate-a",
            "delegate claude:delegate-b",
        ])
    }

    func testDelegatesOfAStoppedParentAreListedUnderAWaitingParentRow() {
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        let other = makeSession("other", threadId: nil)
        let delegateB = makeSession("delegate-b", threadId: T3Fixture.delegateThreadB)

        let entries = SessionListEntry.entries(
            sessions: [delegateA, other, delegateB],
            delegations: T3Fixture.delegations
        )

        XCTAssertEqual(entries.map(describe), [
            "waiting \(T3Fixture.parentName)",
            "delegate claude:delegate-a",
            "delegate claude:delegate-b",
            "claude:other",
        ])
    }

    func testWaitingParentRowIdIsDerivedFromTheParentThread() {
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)

        let entries = SessionListEntry.entries(sessions: [delegateA], delegations: T3Fixture.delegations)

        XCTAssertEqual(entries.first?.id, T3Fixture.waitingParentId)
    }

    func testSessionsWithoutADelegationKeepTheirOrder() {
        let first = makeSession("first", threadId: T3Fixture.delegateThreadA)
        let second = makeSession("second", threadId: nil)

        let entries = SessionListEntry.entries(sessions: [first, second], delegations: [:])

        XCTAssertEqual(entries.map(describe), ["claude:first", "claude:second"])
    }

    func testThreadsNamingEachOtherAsParentAreStillListed() {
        let loopA = makeSession("loop-a", threadId: "thread-a")
        let loopB = makeSession("loop-b", threadId: "thread-b")
        let delegations = [
            "thread-a": T3Delegation(parentThreadId: "thread-b", parentName: "B", title: nil),
            "thread-b": T3Delegation(parentThreadId: "thread-a", parentName: "A", title: nil),
        ]

        let entries = SessionListEntry.entries(sessions: [loopA, loopB], delegations: delegations)

        XCTAssertEqual(entries.map(describe), ["claude:loop-a", "delegate claude:loop-b"])
    }

    // MARK: - Island minis

    func testDelegatesOfARunningParentAreGroupedUnderItsSession() {
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateB = makeSession("delegate-b", threadId: T3Fixture.delegateThreadB)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        let other = makeSession("other", threadId: nil)

        let grouped = T3Delegation.delegatesByParentSession(
            sessions: [delegateB, other, parent, delegateA],
            delegations: T3Fixture.delegations
        )

        XCTAssertEqual(grouped.mapValues { $0.map(\.id) }, ["claude:parent": ["claude:delegate-a", "claude:delegate-b"]])
    }

    func testDelegatesOfAStoppedParentAreNotGrouped() {
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)

        let grouped = T3Delegation.delegatesByParentSession(sessions: [delegateA], delegations: T3Fixture.delegations)

        XCTAssertEqual(grouped.mapValues { $0.map(\.id) }, [:])
    }

    func testADelegatesOwnDelegateIsGroupedUnderTheTopChat() {
        let nestedThreadId = "thread:delegated-task:nested"
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        let nested = makeSession("nested", threadId: nestedThreadId)
        var delegations = T3Fixture.delegations
        delegations[nestedThreadId] = T3Delegation(
            parentThreadId: T3Fixture.delegateThreadA,
            parentName: T3Fixture.delegateTitleA,
            title: "Nested"
        )

        let grouped = T3Delegation.delegatesByParentSession(sessions: [nested, parent, delegateA], delegations: delegations)

        XCTAssertEqual(grouped.mapValues { $0.map(\.id) }, ["claude:parent": ["claude:delegate-a", "claude:nested"]])
    }

    func testThreadsNamingEachOtherAsParentAreNotGrouped() {
        let loopA = makeSession("loop-a", threadId: "thread-a")
        let loopB = makeSession("loop-b", threadId: "thread-b")
        let delegations = [
            "thread-a": T3Delegation(parentThreadId: "thread-b", parentName: "B", title: nil),
            "thread-b": T3Delegation(parentThreadId: "thread-a", parentName: "A", title: nil),
        ]

        let grouped = T3Delegation.delegatesByParentSession(sessions: [loopA, loopB], delegations: delegations)

        XCTAssertEqual(grouped.mapValues { $0.map(\.id) }, [:])
    }

    func testDelegateOfARunningParentGetsNoFullSizeIslandSprite() {
        _ = SessionStore.shared.process(makeDelegateCall(fromSession: "parent", title: T3Fixture.delegateTitleA))
        _ = SessionStore.shared.process(makeEvent(
            sessionId: "delegate",
            event: .sessionStarted,
            t3ThreadId: T3Fixture.delegateThreadA
        ))

        XCTAssertEqual(SessionStore.shared.islandSessions.map(\.id), ["claude:parent"])
    }

    func testChatWithADelegateWaitingOnTheUserOutranksBusyChatsForAnIslandSprite() {
        let busy = (0..<SessionStore.islandSessionLimit).map { index in
            let session = makeSession("busy-\(index)", threadId: nil)
            session.updateProcessingState(isProcessing: true)
            return session
        }
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegate = makeSession("delegate", threadId: T3Fixture.delegateThreadA)
        delegate.updateTask(.waiting)

        let island = SessionStore.islandSessions(
            from: busy + [parent],
            delegatesBySession: [parent.id: [delegate]]
        )

        XCTAssertEqual(island.first?.id, "claude:parent")
    }

    func testChatWithTheSelectedDelegateOutranksBusyChatsForAnIslandSprite() {
        let busy = (0..<SessionStore.islandSessionLimit).map { index in
            let session = makeSession("busy-\(index)", threadId: nil)
            session.updateProcessingState(isProcessing: true)
            return session
        }
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegate = makeSession("delegate", threadId: T3Fixture.delegateThreadA)

        let island = SessionStore.islandSessions(
            from: busy + [parent],
            selected: delegate.sessionKey,
            delegatesBySession: [parent.id: [delegate]]
        )

        XCTAssertEqual(island.first?.id, "claude:parent")
    }

    func testMinisIncludeADelegatesOwnRunningSubagents() {
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        parent.startSubagent(id: "parent-subagent", type: "Explore")
        let delegate = makeSession("delegate", threadId: T3Fixture.delegateThreadA)
        delegate.startSubagent(id: "delegate-subagent", type: "Explore")

        let minis = IslandMini.minis(of: parent, delegates: [delegate])

        XCTAssertEqual(minis.map(\.id), ["parent-subagent", "claude:delegate", "delegate-subagent"])
    }

    func testDelegateShownAsAMiniIsNotCountedAsHiddenFromTheIsland() {
        _ = SessionStore.shared.process(makeDelegateCall(fromSession: "parent", title: T3Fixture.delegateTitleA))
        _ = SessionStore.shared.process(makeEvent(
            sessionId: "delegate",
            event: .sessionStarted,
            t3ThreadId: T3Fixture.delegateThreadA
        ))

        XCTAssertEqual(SessionStore.shared.hiddenIslandSessionCount, 0)
    }

    // MARK: - Session store

    func testParentsDelegateCallRecordsTheDelegation() {
        let expected = T3Delegation(
            parentThreadId: T3Fixture.parentThreadId,
            parentName: "project #1",
            title: T3Fixture.delegateTitleA
        )

        _ = SessionStore.shared.process(makeDelegateCall(fromSession: "parent", title: T3Fixture.delegateTitleA))

        XCTAssertEqual(SessionStore.shared.t3Delegations, [T3Fixture.delegateThreadA: expected])
    }

    func testDelegateSessionIsTitledWithTheTitleItsParentGaveIt() {
        _ = SessionStore.shared.process(makeDelegateCall(fromSession: "parent", title: T3Fixture.delegateTitleA))
        let delegate = SessionStore.shared.process(makeEvent(
            sessionId: "delegate",
            event: .userPromptSubmitted,
            userPrompt: "Review the render loop in depth",
            t3ThreadId: T3Fixture.delegateThreadA
        ))

        XCTAssertEqual(SessionStore.shared.displayTitle(for: delegate), T3Fixture.delegateTitleA)
    }

    func testDelegateCallOutsideT3CodeRecordsNothing() {
        _ = SessionStore.shared.process(makeEvent(
            sessionId: "parent",
            event: .postToolUse,
            t3ThreadId: nil,
            t3DelegatedThreadId: T3Fixture.delegateThreadA
        ))

        XCTAssertEqual(SessionStore.shared.t3Delegations, [:])
    }

    func testDelegateUnknownToHooksIsLookedUpInT3CodesDatabase() async {
        SessionStore.shared.setT3DelegationResolverForTesting { threadId in
            threadId == T3Fixture.delegateThreadB ? T3Fixture.delegationB : nil
        }

        _ = SessionStore.shared.process(makeEvent(
            sessionId: "delegate",
            event: .sessionStarted,
            t3ThreadId: T3Fixture.delegateThreadB
        ))
        _ = await waitUntil(timeout: Self.lookupTimeout) { !SessionStore.shared.t3Delegations.isEmpty }

        XCTAssertEqual(SessionStore.shared.t3Delegations, [T3Fixture.delegateThreadB: T3Fixture.delegationB])
    }

    func testOrdinaryT3ThreadIsNotLookedUpInT3CodesDatabase() async {
        let lookups = LookupRecorder()
        SessionStore.shared.setT3DelegationResolverForTesting { threadId in
            lookups.record(threadId)
            return nil
        }

        _ = SessionStore.shared.process(makeEvent(
            sessionId: "ordinary",
            event: .sessionStarted,
            t3ThreadId: T3Fixture.parentThreadId
        ))
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(lookups.threadIds, [])
    }

    func testDelegateIsLookedUpOnceAcrossItsEvents() async {
        let lookups = LookupRecorder()
        SessionStore.shared.setT3DelegationResolverForTesting { threadId in
            lookups.record(threadId)
            return nil
        }

        for event in [NormalizedAgentEvent.sessionStarted, .userPromptSubmitted, .stop] {
            _ = SessionStore.shared.process(makeEvent(
                sessionId: "delegate",
                event: event,
                t3ThreadId: T3Fixture.delegateThreadA
            ))
        }
        _ = await waitUntil(timeout: Self.lookupTimeout) { !lookups.threadIds.isEmpty }
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(lookups.threadIds, [T3Fixture.delegateThreadA])
    }

    // MARK: - Stop note

    func testPromptAfterAStopNoteIsRecordedWithoutTheNote() {
        let session = makeSession("stopped", threadId: T3Fixture.parentThreadId)

        session.recordUserPrompt(T3Fixture.stopNotePrompt)

        XCTAssertEqual(session.lastUserPrompt, T3Fixture.promptAfterStopNote)
    }

    func testPromptThatOnlyMentionsAUserMessageIsRecordedWhole() {
        let session = makeSession("plain", threadId: T3Fixture.parentThreadId)

        session.recordUserPrompt(T3Fixture.promptMentioningUserMessage)

        XCTAssertEqual(session.lastUserPrompt, T3Fixture.promptMentioningUserMessage)
    }

    func testStopNoteWithoutAUserMessageIsRecordedWhole() {
        let session = makeSession("note-only", threadId: T3Fixture.parentThreadId)

        session.recordUserPrompt(T3Fixture.stopNoteAlone)

        XCTAssertEqual(session.lastUserPrompt, T3Fixture.stopNoteAlone)
    }

    // MARK: - Database reader

    func testReadsADelegatesParentAndTitlesFromT3CodesDatabase() throws {
        let database = try makeDatabase("""
            INSERT INTO orchestration_v2_projection_threads VALUES
              ('\(T3Fixture.parentThreadId)', '\(T3Fixture.parentName)', '{}'),
              ('\(T3Fixture.delegateThreadA)', '\(T3Fixture.delegateTitleA)',
               '{"lineage":{"parentThreadId":"\(T3Fixture.parentThreadId)","relationshipToParent":"subagent"}}');
            """)

        XCTAssertEqual(
            T3ThreadLineageReader.delegation(ofThread: T3Fixture.delegateThreadA, databaseURL: database),
            T3Fixture.delegationA
        )
    }

    func testFindsNoDelegationForAThreadWithoutAParent() throws {
        let database = try makeDatabase("""
            INSERT INTO orchestration_v2_projection_threads VALUES
              ('\(T3Fixture.parentThreadId)', '\(T3Fixture.parentName)', '{}');
            """)

        XCTAssertNil(T3ThreadLineageReader.delegation(ofThread: T3Fixture.parentThreadId, databaseURL: database))
    }

    func testFindsNoDelegationWhenTheDatabaseHasNoThreadsTable() throws {
        let database = try makeDatabase("", schema: "CREATE TABLE unrelated (id TEXT);")

        XCTAssertNil(T3ThreadLineageReader.delegation(ofThread: T3Fixture.delegateThreadA, databaseURL: database))
    }

    func testFindsNoDelegationWithoutADatabase() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")

        XCTAssertNil(T3ThreadLineageReader.delegation(ofThread: T3Fixture.delegateThreadA, databaseURL: missing))
    }

    // MARK: - Final result

    func testStopOfAChatOutsideT3CodeIsAFinalResult() {
        let other = makeSession("other", threadId: nil)

        XCTAssertTrue(T3Delegation.stopIsFinalResult(of: other, sessions: [other], delegations: [:]))
    }

    func testStopOfADelegateIsNotAFinalResult() {
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)

        XCTAssertFalse(T3Delegation.stopIsFinalResult(
            of: delegateA,
            sessions: [parent, delegateA],
            delegations: T3Fixture.delegations
        ))
    }

    func testStopOfADelegateNotYetLookedUpIsNotAFinalResult() {
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)

        XCTAssertFalse(T3Delegation.stopIsFinalResult(of: delegateA, sessions: [delegateA], delegations: [:]))
    }

    func testStopOfAChatWithADelegateStillWorkingIsNotAFinalResult() {
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        let delegateB = makeSession("delegate-b", threadId: T3Fixture.delegateThreadB)
        delegateA.updateTask(.idle)
        delegateB.updateTask(.working)

        XCTAssertFalse(T3Delegation.stopIsFinalResult(
            of: parent,
            sessions: [parent, delegateA, delegateB],
            delegations: T3Fixture.delegations
        ))
    }

    func testStopOfAChatWithADelegateWaitingOnTheUserIsNotAFinalResult() {
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        delegateA.updateTask(.waiting)

        XCTAssertFalse(T3Delegation.stopIsFinalResult(
            of: parent,
            sessions: [parent, delegateA],
            delegations: T3Fixture.delegations
        ))
    }

    func testStopOfAChatWhoseDismissedDelegateHasADelegateStillWorkingIsNotAFinalResult() {
        let nestedThreadId = "thread:delegated-task:nested"
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let nested = makeSession("nested", threadId: nestedThreadId)
        nested.updateTask(.working)
        var delegations = T3Fixture.delegations
        delegations[nestedThreadId] = T3Delegation(
            parentThreadId: T3Fixture.delegateThreadA,
            parentName: T3Fixture.delegateTitleA,
            title: nil
        )

        XCTAssertFalse(T3Delegation.stopIsFinalResult(of: parent, sessions: [parent, nested], delegations: delegations))
    }

    func testStopOfAChatBesideDelegatesNamingEachOtherAsParentIsAFinalResult() {
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        delegateA.updateTask(.working)
        let delegations = [
            T3Fixture.delegateThreadA: T3Delegation(parentThreadId: T3Fixture.delegateThreadB, parentName: "B", title: nil),
            T3Fixture.delegateThreadB: T3Delegation(parentThreadId: T3Fixture.delegateThreadA, parentName: "A", title: nil),
        ]

        XCTAssertTrue(T3Delegation.stopIsFinalResult(of: parent, sessions: [parent, delegateA], delegations: delegations))
    }

    func testStopOfAChatWhoseDelegatesHaveAllFinishedIsAFinalResult() {
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        let delegateB = makeSession("delegate-b", threadId: T3Fixture.delegateThreadB)
        delegateA.updateTask(.idle)
        delegateB.updateTask(.idle)

        XCTAssertTrue(T3Delegation.stopIsFinalResult(
            of: parent,
            sessions: [parent, delegateA, delegateB],
            delegations: T3Fixture.delegations
        ))
    }

    func testStopOfAChatBesideAnotherChatsWorkingDelegateIsAFinalResult() {
        let other = makeSession("other", threadId: "0b1c2d3e-other-thread")
        let parent = makeSession("parent", threadId: T3Fixture.parentThreadId)
        let delegateA = makeSession("delegate-a", threadId: T3Fixture.delegateThreadA)
        delegateA.updateTask(.working)

        XCTAssertTrue(T3Delegation.stopIsFinalResult(
            of: other,
            sessions: [other, parent, delegateA],
            delegations: T3Fixture.delegations
        ))
    }

    // MARK: - Helpers

    private func describe(_ entry: SessionListEntry) -> String {
        switch entry {
        case .session(let session, let isDelegate): (isDelegate ? "delegate " : "") + session.id
        case .waitingParent(_, let name): "waiting \(name)"
        }
    }

    private func makeSession(_ sessionId: String, threadId: String?) -> SessionData {
        let session = SessionData(sessionId: sessionId, provider: .claude, cwd: "/tmp/project")
        session.updateT3ThreadId(threadId)
        return session
    }

    private func makeDelegateCall(fromSession sessionId: String, title: String) -> HookEvent {
        makeEvent(
            sessionId: sessionId,
            event: .postToolUse,
            tool: "mcp__t3-code__delegate_task",
            toolInput: ["title": AnyCodable(title)],
            t3ThreadId: T3Fixture.parentThreadId,
            t3DelegatedThreadId: T3Fixture.delegateThreadA
        )
    }

    private func makeEvent(
        sessionId: String,
        event: NormalizedAgentEvent,
        tool: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        userPrompt: String? = nil,
        t3ThreadId: String?,
        t3DelegatedThreadId: String? = nil
    ) -> HookEvent {
        HookEvent(
            provider: .claude,
            rawSessionId: sessionId,
            transcriptPath: nil,
            cwd: "/tmp/project",
            event: event,
            status: "processing",
            tool: tool,
            toolInput: toolInput,
            userPrompt: userPrompt,
            t3ThreadId: t3ThreadId,
            t3DelegatedThreadId: t3DelegatedThreadId
        )
    }

    private func makeDatabase(
        _ rows: String,
        schema: String = "CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, title TEXT NOT NULL, payload_json TEXT NOT NULL);"
    ) throws -> URL {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("t3-\(UUID().uuidString).sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: database) }
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [database.path, schema + "\n" + rows]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0, "precondition: the database was created")
        return database
    }

    private func waitUntil(timeout: TimeInterval, condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

private final class LookupRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var threadIds: [String] {
        lock.withLock { recorded }
    }

    func record(_ threadId: String) {
        lock.withLock { recorded.append(threadId) }
    }
}
