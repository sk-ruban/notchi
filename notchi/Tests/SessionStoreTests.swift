import XCTest
@testable import notchi

@MainActor
final class SessionStoreTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders.
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        SessionStore.shared.setClaudeSessionNameBySessionIdResolverForTesting { _, _ in nil }
        // Keep the real last-used mascot preference out of tests.
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
    }

    override func tearDown() async throws {
        let sessionKeys = Array(SessionStore.shared.sessions.keys)
        sessionKeys.forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        try await super.tearDown()
    }

    func testProcessingACodexEventRecordsCodexAsTheLastUsedProvider() {
        let expectedProviders: [AgentProvider] = [.codex]
        var recordedProviders: [AgentProvider] = []
        SessionStore.shared.setLastUsedProviderRecorderForTesting { recordedProviders.append($0) }

        _ = SessionStore.shared.process(
            makeEvent(sessionId: "last-used-codex", provider: .codex, event: .sessionStarted, status: "waiting_for_input")
        )

        XCTAssertEqual(recordedProviders, expectedProviders)
    }

    func testCodexPermissionModeComesFromRolloutNotHookPayload() async throws {
        let rollout = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStoreCodexMode-\(UUID().uuidString).jsonl")
        try #"{"type":"turn_context","payload":{"approval_policy":"on-request","sandbox_policy":{"type":"read-only"}}}"#
            .appending("\n")
            .write(to: rollout, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: rollout) }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "codex-mode-\(UUID().uuidString)",
            provider: .codex,
            transcriptPath: rollout.path,
            event: .userPromptSubmitted,
            status: "processing",
            permissionMode: "default"
        ))

        XCTAssertEqual(session.permissionMode, "default", "hook payload mode must not be applied for Codex")

        for _ in 0..<100 where session.permissionMode == "default" {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.permissionMode, CodexPermissionMode.readOnly)
        XCTAssertEqual(session.currentModeDisplay, "Read Only")
    }

    func testStaleCodexPermissionModeScanDoesNotOverwriteNewerResult() async throws {
        let store = SessionStore.shared
        store.setCodexPermissionModeResolverForTesting { transcriptPath in
            if transcriptPath.hasSuffix("slow.jsonl") {
                Thread.sleep(forTimeInterval: 0.3)
                return CodexPermissionMode.readOnly
            }
            return CodexPermissionMode.fullAccess
        }
        let sessionId = "codex-stale-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/\(sessionId)/slow.jsonl",
            event: .userPromptSubmitted,
            status: "processing"
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            transcriptPath: "/tmp/\(sessionId)/fast.jsonl",
            event: .stop,
            status: "waiting_for_input"
        ))

        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(session.permissionMode, CodexPermissionMode.fullAccess)
    }

    func testSwitchingBranchClearsPullRequestWhileLookupIsPending() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePRSwitch-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/a\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let prForA = GitPullRequest(number: 7, url: "https://github.com/sk-ruban/notchi/pull/7")
        SessionStore.shared.setGitPullRequestResolverForTesting { branch, _ in
            branch == "feat/a" ? .resolved(prForA) : .pending
        }

        let sessionId = "pr-switch-\(UUID().uuidString)"
        let session = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))
        for _ in 0..<100 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, prForA)

        try "ref: refs/heads/feat/b\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .stop,
            status: "waiting_for_input"
        ))
        for _ in 0..<100 where session.gitBranch != "feat/b" {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitBranch, "feat/b")
        XCTAssertNil(session.gitPullRequest, "old branch's PR must not stay paired with the new branch")
    }

    func testSlowLookupStillPublishesWhenALaterEventArrivesFirst() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePRRace-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/race\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let pr = GitPullRequest(number: 9, url: "https://github.com/sk-ruban/notchi/pull/9")
        let firstLookup = FirstCallGate()
        SessionStore.shared.setGitPullRequestResolverForTesting { _, _ in
            if firstLookup.claim() {
                Thread.sleep(forTimeInterval: 0.2)
                return .resolved(pr)
            }
            return .pending
        }

        let sessionId = "pr-race-\(UUID().uuidString)"
        let session = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))
        for _ in 0..<100 where !firstLookup.hasClaimed {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(firstLookup.hasClaimed, "the first event's lookup must be in flight before the second event fires")
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: repo.path,
            event: .stop,
            status: "waiting_for_input"
        ))

        for _ in 0..<100 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, pr, "slow lookup must publish even after a later event bumped the generation")
    }

    func testPushLikeToolCommandsInvalidateThePullRequestCache() {
        let invalidated = InvalidationRecorder()
        SessionStore.shared.setGitPullRequestCacheInvalidatorForTesting { cwd in
            invalidated.record(cwd)
        }
        let sessionId = "pr-invalidate-\(UUID().uuidString)"

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolInput: ["command": AnyCodable("git push -u origin feat/x && gh pr create")]
        ))
        XCTAssertEqual(invalidated.values, ["/repo"])

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolInput: ["command": AnyCodable("git status")]
        ))
        XCTAssertEqual(invalidated.values, ["/repo"], "a read-only command must not invalidate")
    }

    func testCodexStylePushInvalidatesViaPreToolUseCommandAndPostToolUseCompletion() {
        let invalidated = InvalidationRecorder()
        SessionStore.shared.setGitPullRequestCacheInvalidatorForTesting { cwd in
            invalidated.record(cwd)
        }
        let sessionId = "pr-armed-\(UUID().uuidString)"

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .preToolUse,
            status: "processing",
            tool: "shell",
            toolInput: ["command": AnyCodable("git push origin feat/x")]
        ))
        XCTAssertEqual(invalidated.values, [], "invalidation must wait until the command finished")

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell"
        ))
        XCTAssertEqual(invalidated.values, ["/repo"])

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell"
        ))
        XCTAssertEqual(invalidated.values, ["/repo"], "the armed invalidation must fire only once")
    }

    func testUnrelatedOverlappingCompletionDoesNotConsumeThePushInvalidation() {
        let invalidated = InvalidationRecorder()
        SessionStore.shared.setGitPullRequestCacheInvalidatorForTesting { cwd in
            invalidated.record(cwd)
        }
        let sessionId = "pr-overlap-\(UUID().uuidString)"

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .preToolUse,
            status: "processing",
            tool: "shell",
            toolUseId: "push-call",
            toolInput: ["command": AnyCodable("git push origin feat/x")]
        ))
        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell",
            toolUseId: "unrelated-call"
        ))
        XCTAssertEqual(invalidated.values, [], "an unrelated completion must not consume the push arm")

        _ = SessionStore.shared.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/repo",
            event: .postToolUse,
            status: "processing",
            tool: "shell",
            toolUseId: "push-call"
        ))
        XCTAssertEqual(invalidated.values, ["/repo"], "the push completion itself must invalidate")
    }

    func testCommandLikelyChangedPullRequestsMatchesPushAndGhPrOnly() {
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git push origin main"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git   push"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git -C /repo push"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("git --no-pager push --force-with-lease"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("cd /repo && git push"))
        XCTAssertTrue(SessionStore.commandLikelyChangedPullRequests("gh pr merge 118 --rebase"))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("git pull --rebase"))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("gh project list"))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("echo \"git push\""))
        XCTAssertFalse(SessionStore.commandLikelyChangedPullRequests("echo pushed"))
    }

    func testPeriodicSweepPicksUpANewPullRequestWithoutFurtherEvents() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePRSweep-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/sweep\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let pr = GitPullRequest(number: 118, url: "https://github.com/sk-ruban/notchi/pull/118")
        let lookupCount = Counter()
        SessionStore.shared.setGitRefreshIntervalForTesting(.milliseconds(50))
        SessionStore.shared.setGitPullRequestResolverForTesting { _, _ in
            lookupCount.increment()
            return .resolved(lookupCount.value >= 2 ? pr : nil)
        }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "pr-sweep-\(UUID().uuidString)",
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))

        for _ in 0..<200 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, pr, "the periodic sweep must publish a PR that appears after the last event")
        XCTAssertGreaterThanOrEqual(lookupCount.value, 2)
    }

    func testGitPullRequestIsResolvedForTheSessionBranch() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStorePR-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/pr-label\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let expected = GitPullRequest(number: 116, url: "https://github.com/sk-ruban/notchi/pull/116")
        SessionStore.shared.setGitPullRequestResolverForTesting { branch, _ in
            .resolved(branch == "feat/pr-label" ? expected : nil)
        }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "pr-label-\(UUID().uuidString)",
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))

        for _ in 0..<100 where session.gitPullRequest == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitPullRequest, expected)
        XCTAssertEqual(session.gitBranch, "feat/pr-label")
    }

    func testGitBranchIsResolvedOffMainActorAfterProcessingEvent() async throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionStoreGitBranch-\(UUID().uuidString)")
        let gitDir = repo.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feat/async-branch\n"
            .write(to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: repo) }

        let session = SessionStore.shared.process(makeEvent(
            sessionId: "git-branch-\(UUID().uuidString)",
            cwd: repo.path,
            event: .userPromptSubmitted,
            status: "processing"
        ))

        XCTAssertNil(session.gitBranch, "branch must not be read synchronously on the main actor")

        for _ in 0..<100 where session.gitBranch == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.gitBranch, "feat/async-branch")
    }

    func testUserPromptSubmitClearsPreviousTurnToolEventsAndAssistantMessages() {
        let sessionId = "turn-reset-\(UUID().uuidString)"
        let store = SessionStore.shared

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "first"
        ))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "processing",
            tool: "Read",
            toolUseId: "tool-1"
        ))
        session.recordAssistantMessages([
            AssistantMessage(id: UUID().uuidString, text: "Old reply", timestamp: Date())
        ])

        XCTAssertEqual(session.recentEvents.count, 1)
        XCTAssertEqual(session.recentAssistantMessages.count, 1)

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second"
        ))

        XCTAssertTrue(session.recentEvents.isEmpty)
        XCTAssertTrue(session.recentAssistantMessages.isEmpty)
        XCTAssertEqual(session.lastUserPrompt, "second")
        XCTAssertFalse(session.lastUserPromptHasAttachments)
    }

    func testSubagentStopLeavesTheWorkingParentWorkingAndProcessing() {
        let sessionId = "subagent-stop-working-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "explore the codebase"
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "Agent",
            toolUseId: "agent-1"
        ))

        _ = store.process(makeEvent(sessionId: sessionId, event: .subagentStop, status: "waiting_for_input"))

        XCTAssertEqual(session.task, .working)
        XCTAssertTrue(session.isProcessing)
    }

    func testSubagentStopKeepsTheParentsPendingPermissionRequest() async {
        let sessionId = "subagent-stop-permission-\(UUID().uuidString)"
        let store = SessionStore.shared
        let broker = HookInteractionResponseBroker.shared
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("rm -rf build")],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            broker.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        // A parallel subagent finishing must not dismiss another agent's permission card.
        _ = store.process(makeEvent(sessionId: sessionId, event: .subagentStop, status: "waiting_for_input"))
        let stillWaiting = broker.isWaitingForResponse(requestId: requestId)
        broker.abandonWait(requestId: requestId)
        _ = await responseTask.value

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, 1)
        XCTAssertTrue(stillWaiting)
    }

    func testTaskNotificationPromptKeepsTheActivityFeedAndARunningSubagentsCard() {
        let sessionId = "task-notification-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedFeedCount = 1
        let expectedQuestionCount = 1
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "Read",
            toolUseId: "tool-read"
        ))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        // Claude wakes the parent with this injected prompt when another background subagent finishes.
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: Self.taskNotificationPrompt
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.recentEvents.count, expectedFeedCount)
        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
    }

    func testTaskNotificationPromptKeepsARunningSubagentsHookWaiting() async {
        let sessionId = "task-notification-wait-\(UUID().uuidString)"
        let store = SessionStore.shared
        let broker = HookInteractionResponseBroker.shared
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("touch marker.txt")],
            interactionRequestId: requestId,
            agentId: "agent-1",
            agentType: "Explore"
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            broker.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: Self.taskNotificationPrompt
        ))
        let stillWaiting = broker.isWaitingForResponse(requestId: requestId)
        broker.abandonWait(requestId: requestId)
        _ = await responseTask.value

        XCTAssertTrue(stillWaiting)
    }

    func testTaskNotificationPromptClearsTheParentsOwnLeftoverCard() {
        let sessionId = "task-notification-own-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: ["command": AnyCodable("rm -rf build")]
        ))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: Self.taskNotificationPrompt
        ))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    private static let taskNotificationPrompt = "<task-notification>\n<task-id>a925e7f0f08007ab6</task-id>\n</task-notification>"

    // MARK: - Subagents

    func testSubagentToolUseLeavesAnIdleParentIdleAndLandsInItsOwnActivity() {
        let sessionId = "subagent-idle-parent-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedTools: [String?] = ["Bash"]
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .preToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertEqual(session.task, .idle)
        XCTAssertFalse(session.isProcessing)
        XCTAssertTrue(session.recentEvents.isEmpty)
        XCTAssertEqual(session.subagents["agent-1"]?.events.map(\.tool), expectedTools)
    }

    func testSubagentStartTakesTheDescriptionOfTheOldestAgentCallOfItsType() {
        let sessionId = "subagent-fifo-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedExploreDescription = "Count txt files"
        let expectedGeneralDescription = "Make marker file"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-3", type: "general-purpose", description: "Make marker file"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-gp", agentType: "general-purpose"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-gp"]?.description, expectedGeneralDescription)
        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedExploreDescription)
    }

    func testAgentResultCorrectsADescriptionMatchedByOrder() {
        let sessionId = "subagent-relabel-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count md files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        // The second call's subagent starts first, so matching by order gives it the first call's description.
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        _ = store.process(agentCall(sessionId: sessionId, event: .postToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files", spawnedAgentId: "agent-2"))

        XCTAssertEqual(session.subagents["agent-2"]?.description, expectedDescription)
    }

    func testAgentResultArrivingBeforeItsStartEventLabelsTheSubagent() {
        let sessionId = "subagent-early-result-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count md files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .postToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files", spawnedAgentId: "agent-2"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        XCTAssertEqual(session.subagents["agent-2"]?.description, expectedDescription)
    }

    func testSubagentPermissionRequestPutsTheAgentLabelOnTheCard() {
        let sessionId = "subagent-permission-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedHeader = "Explore · Find auth handlers"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Find auth handlers"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.subagents["agent-1"]?.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.first?.header, expectedHeader)
    }

    func testAnsweredSubagentPermissionReturnsAWorkingParentToWorking() {
        let sessionId = "subagent-answered-working-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testAnsweredBackgroundSubagentPermissionReturnsAnIdleParentToIdle() {
        let sessionId = "subagent-answered-idle-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .idle)
    }

    func testParentToolUseKeepsASubagentsPermissionCardAndKeepsWaiting() {
        let sessionId = "subagent-card-parent-tool-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedQuestionCount = 1
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(makeEvent(sessionId: sessionId, event: .preToolUse, status: "running_tool", tool: "Read", toolUseId: "parent-read"))

        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
        XCTAssertEqual(session.task, .waiting)
    }

    func testStopKeepsTheCardOfABackgroundSubagentThatIsStillRunning() {
        let sessionId = "subagent-card-stop-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedQuestionCount = 1
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .stop,
            status: "waiting_for_input",
            runningSubagents: [RunningSubagent(id: "agent-1", agentType: "Explore", description: nil)]
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
    }

    func testStopKeepsOnlyTheReportedSubagentsAndAddsOnesNeverSeenStarting() {
        let sessionId = "subagent-reconcile-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedIds: Set<String> = ["agent-2", "agent-3"]
        let expectedLateDescription = "Started before notchi"
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .stop,
            status: "waiting_for_input",
            runningSubagents: [
                RunningSubagent(id: "agent-2", agentType: "Explore", description: nil),
                RunningSubagent(id: "agent-3", agentType: "general-purpose", description: "Started before notchi"),
            ]
        ))

        XCTAssertEqual(Set(session.subagents.keys), expectedIds)
        XCTAssertEqual(session.subagents["agent-3"]?.description, expectedLateDescription)
    }

    func testSubagentStopRemovesTheSubagentAndTheCardItWasWaitingOn() {
        let sessionId = "subagent-stop-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        XCTAssertEqual(session.task, .working)
        XCTAssertTrue(session.subagents.isEmpty)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testLateToolEventAfterSubagentStopDoesNotBringTheSubagentBack() {
        let sessionId = "subagent-late-event-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .preToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testParentToolUseSettlesACardWhoseSubagentWasCleared() {
        let sessionId = "subagent-orphan-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-1", tool: "Bash"))
        // An interrupt or a long sleep drops subagents without their SubagentStop.
        session.clearSubagents()

        _ = store.process(makeEvent(sessionId: sessionId, event: .preToolUse, status: "running_tool", tool: "Read", toolUseId: "parent-read"))

        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testDenyingABackgroundSubagentsCardInNotchiLeavesTheIdleParentIdle() async {
        let sessionId = "subagent-notchi-deny-\(UUID().uuidString)"
        let store = SessionStore.shared
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("touch marker.txt")],
            interactionRequestId: requestId,
            agentId: "agent-1",
            agentType: "Explore"
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        store.cancelPendingQuestion(in: session.sessionKey)
        _ = await responseTask.value

        XCTAssertEqual(session.task, .idle)
    }

    func testSubagentEventLeavesTheParentsPermissionModeAlone() {
        let sessionId = "subagent-permission-mode-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedMode = "plan"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "go",
            permissionMode: "plan"
        ))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .subagentStarted,
            status: "running_tool",
            permissionMode: "default",
            agentId: "agent-1",
            agentType: "Explore"
        ))

        XCTAssertEqual(session.permissionMode, expectedMode)
    }

    func testSubagentStopLeavesAnotherSubagentsCard() {
        let sessionId = "subagent-stop-other-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedQuestionCount = 1
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-2", tool: "Bash"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        XCTAssertEqual(session.pendingQuestions.count, expectedQuestionCount)
    }

    func testSubagentContinuedUnderAFinishedIdIsTrackedAgainOnItsStart() {
        let sessionId = "subagent-resumed-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedType = "Explore"
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-1"]?.type, expectedType)
    }

    func testStopStillListingAJustStoppedSubagentDoesNotBringItBack() {
        let sessionId = "subagent-stale-stop-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .stop,
            status: "waiting_for_input",
            runningSubagents: [RunningSubagent(id: "agent-1", agentType: "Explore", description: nil)]
        ))

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testAgentCallWithoutATypeLabelsTheSubagentThatStartsWithTheDefaultType() {
        let sessionId = "subagent-untyped-spawn-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Make marker file"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "Agent",
            toolUseId: "tu-1",
            toolInput: ["description": AnyCodable("Make marker file"), "prompt": AnyCodable("Do it")]
        ))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1", agentType: "general-purpose"))

        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedDescription)
    }

    func testLateToolEventFromAFinishedSubagentLandsInItsOwnActivity() {
        let sessionId = "subagent-late-activity-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedTools: [String?] = ["Bash"]
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .preToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t9"))

        XCTAssertEqual(session.feedSubagent(id: "agent-1")?.events.map(\.tool), expectedTools)
    }

    func testSubagentDroppedByStopStaysGoneAfterALateToolEvent() {
        let sessionId = "subagent-dropped-late-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input", runningSubagents: []))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.subagents.isEmpty)
    }

    func testCorrectedDescriptionRelabelsTheSubagentsPermissionCard() {
        let sessionId = "subagent-relabel-card-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedHeader = "Explore · Count md files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .permissionRequest, agentId: "agent-2", tool: "Bash"))

        _ = store.process(agentCall(sessionId: sessionId, event: .postToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files", spawnedAgentId: "agent-2"))

        XCTAssertEqual(session.pendingQuestions.first?.header, expectedHeader)
    }

    func testFinishedSubagentLeavesTheFeedOnTheNextPrompt() {
        let sessionId = "subagent-feed-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedIdsBeforePrompt = ["agent-1"]
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        XCTAssertEqual(session.feedSubagents.map(\.id), expectedIdsBeforePrompt)

        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))

        XCTAssertTrue(session.feedSubagents.isEmpty)
    }

    func testLateToolEventAfterTheNextPromptDoesNotBringAFinishedSubagentBack() {
        let sessionId = "subagent-late-after-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.feedSubagents.isEmpty)
    }

    func testLateToolEventFromASubagentFirstSeenStoppingDoesNotShowItRunning() {
        let sessionId = "subagent-first-seen-stopping-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertTrue(session.feedSubagents.isEmpty)
    }

    func testContinuedSubagentLeavesAPendingAgentCallToTheSubagentItStarts() {
        let sessionId = "subagent-continued-pending-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count md files"
        let session = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-2"))

        XCTAssertEqual(session.subagents["agent-2"]?.description, expectedDescription)
    }

    func testSubagentContinuedAfterANewPromptKeepsItsDescription() {
        let sessionId = "subagent-continued-after-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count txt files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))
        // Another call is pending, which the continued subagent must not take its name from.
        _ = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-2", type: "Explore", description: "Count md files"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedDescription)
    }

    func testRepeatedStopKeepsTheNameOfASubagentContinuedAfterANewPrompt() {
        let sessionId = "subagent-repeated-stop-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedDescription = "Count txt files"
        let session = store.process(agentCall(sessionId: sessionId, event: .preToolUse, toolUseId: "tu-1", type: "Explore", description: "Count txt files"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStop, agentId: "agent-1"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "next"))

        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))

        XCTAssertEqual(session.subagents["agent-1"]?.description, expectedDescription)
    }

    func testSubagentToolUseWakesItsSleepingParentToWorkingDuringItsTurn() {
        let sessionId = "subagent-wakes-parent-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .userPromptSubmitted, status: "processing", userPrompt: "go"))
        _ = store.process(subagentEvent(sessionId: sessionId, event: .subagentStarted, agentId: "agent-1"))
        session.updateTask(.sleeping)

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertEqual(session.task, .working)
    }

    func testSubagentToolUseWakesASleepingParentWithAnOpenQuestionToWaiting() {
        let sessionId = "subagent-wakes-waiting-parent-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: ["command": AnyCodable("rm -rf build")]
        ))
        session.updateTask(.sleeping)

        _ = store.process(subagentEvent(sessionId: sessionId, event: .postToolUse, agentId: "agent-1", tool: "Bash", toolUseId: "t1"))

        XCTAssertEqual(session.task, .waiting)
    }

    func testSubagentSeenOnlyThroughItsToolUseStillAppears() {
        let sessionId = "subagent-mid-run-\(UUID().uuidString)"
        let store = SessionStore.shared
        let expectedType = "general-purpose"

        let session = store.process(subagentEvent(
            sessionId: sessionId,
            event: .preToolUse,
            agentId: "agent-1",
            agentType: "general-purpose",
            tool: "Bash",
            toolUseId: "t1"
        ))

        XCTAssertEqual(session.subagents["agent-1"]?.type, expectedType)
    }

    func testSubagentStopWakesASleepingParentToIdle() {
        let sessionId = "subagent-stop-sleeping-\(UUID().uuidString)"
        let store = SessionStore.shared
        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        session.updateTask(.sleeping)

        _ = store.process(makeEvent(sessionId: sessionId, event: .subagentStop, status: "waiting_for_input"))

        XCTAssertEqual(session.task, .idle)
    }

    func testHarnessInjectedPromptsKeepThePreviousUserPrompt() {
        let store = SessionStore.shared
        let sessionId = "injected-prompt-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "fix the panel please"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "<task-notification>\n<task-id>abc</task-id>\n</task-notification>"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "[SYSTEM NOTIFICATION - NOT USER INPUT] something finished"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "<agent-message from=\"a8e08302535266089\">\n[Subagent hand-back] report\n</agent-message>"
        ))
        XCTAssertEqual(session.lastUserPrompt, "fix the panel please")
    }

    func testIsHarnessInjectedPromptMatchesMarkersOnlyAtTheStart() {
        XCTAssertTrue(SessionData.isHarnessInjectedPrompt("<task-notification>\nstuff"))
        XCTAssertTrue(SessionData.isHarnessInjectedPrompt("  <system-reminder>\nstuff"))
        XCTAssertTrue(SessionData.isHarnessInjectedPrompt("<agent-message from=\"a8e08302535266089\">\nstuff"))
        XCTAssertTrue(SessionData.isHarnessInjectedPrompt("Delegated task node:delegated-task:1 (Review A) in child thread thread:1 [completed]:\ndone"))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt("Delegated task results look wrong, check them"))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt("tell me about <task-notification> blocks"))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt("why does it say <agent-message from=\"x\"> here?"))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt(nil))
        XCTAssertFalse(SessionData.isHarnessInjectedPrompt("normal prompt"))
    }

    func testLongPromptsAreStoredInFullButTruncatedInTheDisplayTitle() {
        let store = SessionStore.shared
        let longPrompt = String(repeating: "a", count: 500)
        let session = store.process(makeEvent(
            sessionId: "long-prompt-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: longPrompt
        ))

        XCTAssertEqual(session.lastUserPrompt, longPrompt)
        let title = store.displayTitle(for: session)
        XCTAssertTrue(title.hasSuffix("..."))
        XCTAssertLessThan(title.count, 130)
    }

    func testUserPromptSubmitTracksAttachmentStateSeparatelyFromPromptText() {
        let sessionId = "attached-prompt-\(UUID().uuidString)"
        let store = SessionStore.shared

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "testing",
            userPromptHasAttachments: true
        ))

        XCTAssertEqual(session.lastUserPrompt, "testing")
        XCTAssertTrue(session.lastUserPromptHasAttachments)

        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "plain",
            userPromptHasAttachments: false
        ))

        XCTAssertEqual(session.lastUserPrompt, "plain")
        XCTAssertFalse(session.lastUserPromptHasAttachments)
    }

    func testAttachmentOnlyUserPromptStillRecordsPromptSubmission() {
        let store = SessionStore.shared

        let session = store.process(makeEvent(
            sessionId: "attachment-only-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: nil,
            userPromptHasAttachments: true
        ))

        XCTAssertNil(session.lastUserPrompt)
        XCTAssertTrue(session.lastUserPromptHasAttachments)
        XCTAssertNotNil(session.promptSubmitTime)
    }

    func testProcessResolvesHostBundleIdentifierOnceForNewProcessId() {
        let store = SessionStore.shared
        var resolvedProcessIds: [pid_t] = []
        store.setHostBundleIdentifierResolverForTesting { processId in
            resolvedProcessIds.append(processId)
            return "com.t3tools.t3code"
        }
        defer { store.resetHostBundleIdentifierResolverForTesting() }
        let sessionId = "host-resolution-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .sessionStarted,
            status: "waiting_for_input",
            codexProcessId: 42
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .stop,
            status: "waiting_for_input",
            codexProcessId: 42
        ))

        XCTAssertEqual(session.hostBundleIdentifier, "com.t3tools.t3code")
        XCTAssertEqual(resolvedProcessIds, [42])
    }

    func testClaudeSessionNameReplacesProjectLabel() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { processId, _, _ in
            processId == 4242 ? "tally-domain-audit" : nil
        }

        let session = store.process(makeEvent(
            sessionId: "claude-name-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "check the audit",
            claudeProcessId: 4242
        ))

        let named = await waitUntil(timeout: 1) { session.claudeSessionName != nil }
        XCTAssertTrue(named)
        XCTAssertEqual(store.displaySessionLabel(for: session), "tally-domain-audit")
        XCTAssertEqual(store.displayTitle(for: session), "tally-domain-audit - check the audit")
    }

    // A session already running when Notchi launches reports its process id only on its next prompt.
    func testClaudeSessionNameIsFoundBySessionIdBeforeTheProcessIdIsKnown() async {
        let store = SessionStore.shared
        let sessionId = "claude-running-\(UUID().uuidString)"
        store.setClaudeSessionNameBySessionIdResolverForTesting { id, _ in
            id == sessionId ? "billing-fix" : nil
        }

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool"
        ))

        let named = await waitUntil(timeout: 1) { session.claudeSessionName != nil }
        XCTAssertTrue(named)
        XCTAssertEqual(store.displaySessionLabel(for: session), "billing-fix")
    }

    func testSessionIdLookupRunsOnceForASession() async {
        let store = SessionStore.shared
        let lookups = Counter()
        store.setClaudeSessionNameBySessionIdResolverForTesting { _, _ in
            lookups.increment()
            return nil
        }
        let sessionId = "claude-unnamed-\(UUID().uuidString)"

        _ = store.process(makeEvent(sessionId: sessionId, event: .preToolUse, status: "running_tool"))
        _ = store.process(makeEvent(sessionId: sessionId, event: .postToolUse, status: "processing"))
        _ = await waitUntil(timeout: 1) { lookups.value >= 1 }
        _ = await waitUntil(timeout: 0.3) { lookups.value > 1 }

        XCTAssertEqual(lookups.value, 1)
    }

    func testClaudeSessionNameIsReadFromTheSessionsOwnAccountDirectory() async {
        let personalAccount = "/Users/someone/.claude-personal"
        let store = SessionStore.shared
        let readDirectories = InvalidationRecorder()
        store.setClaudeSessionNameResolverForTesting { _, _, directory in
            readDirectories.record(directory?.path ?? "<default>")
            return "personal-review"
        }

        let session = store.process(makeEvent(
            sessionId: "claude-account-name-\(UUID().uuidString)",
            transcriptPath: "\(personalAccount)/projects/-tmp/1b2c.jsonl",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4244,
            claudeConfigDir: personalAccount
        ))

        _ = await waitUntil(timeout: 1) { session.claudeSessionName != nil }
        XCTAssertEqual(readDirectories.values, [personalAccount])
    }

    // T3 Code names the thread shortly after the reply ends; the re-check must wait for that.
    private static let threadNamedAfterReplyEnd: Duration = .milliseconds(100)
    private static let testNameRecheckDelay: Duration = .milliseconds(300)

    func testClaudeSessionNameSetShortlyAfterAReplyShowsOnceTheRecheckRuns() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameRecheckDelayForTesting(Self.testNameRecheckDelay)
        let threadNamed = Counter()
        store.setClaudeSessionNameResolverForTesting { _, _, _ in
            threadNamed.value > 0 ? "Test Thread" : nil
        }
        let sessionId = "claude-late-name-\(UUID().uuidString)"
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hey test",
            claudeProcessId: 4245
        ))

        let session = store.process(makeEvent(sessionId: sessionId, event: .stop, status: "waiting_for_input"))
        try? await Task.sleep(for: Self.threadNamedAfterReplyEnd)
        threadNamed.increment()

        _ = await waitUntil(timeout: 2) { session.claudeSessionName != nil }
        XCTAssertEqual(session.claudeSessionName, "Test Thread")
    }

    func testNamingASessionRenumbersTheRestOfItsProject() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { processId, _, _ in
            processId == 4243 ? "review" : nil
        }

        let named = store.process(makeEvent(
            sessionId: "claude-renumber-1-\(UUID().uuidString)",
            cwd: "/tmp/notchi",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4243
        ))
        let unnamed = store.process(makeEvent(
            sessionId: "claude-renumber-2-\(UUID().uuidString)",
            cwd: "/tmp/notchi",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4244
        ))
        XCTAssertEqual(store.displaySessionLabel(for: unnamed), "notchi #2")

        let didName = await waitUntil(timeout: 1) { named.claudeSessionName != nil }
        XCTAssertTrue(didName)
        XCTAssertEqual(store.displaySessionLabel(for: named), "review")
        XCTAssertEqual(store.displaySessionLabel(for: unnamed), "notchi #1")
    }

    func testClaudeSessionNameClearsWhenLookupStopsReturningIt() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { _, _, _ in "review" }
        let sessionId = "claude-clear-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4245
        ))
        let named = await waitUntil(timeout: 1) { session.claudeSessionName == "review" }
        XCTAssertTrue(named)

        store.setClaudeSessionNameResolverForTesting { _, _, _ in nil }
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "next",
            claudeProcessId: 4245
        ))
        let cleared = await waitUntil(timeout: 1) { session.claudeSessionName == nil }
        XCTAssertTrue(cleared)
    }

    func testDuplicateClaudeSessionNamesKeepNumbers() async {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { _, _, _ in "review" }

        let first = store.process(makeEvent(
            sessionId: "claude-dup-1-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4246
        ))
        let second = store.process(makeEvent(
            sessionId: "claude-dup-2-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4247
        ))

        let bothNamed = await waitUntil(timeout: 1) {
            first.claudeSessionName != nil && second.claudeSessionName != nil
        }
        XCTAssertTrue(bothNamed)
        XCTAssertEqual(store.displaySessionLabel(for: first), "review #1")
        XCTAssertEqual(store.displaySessionLabel(for: second), "review #2")
    }

    func testStaleClaudeSessionNameLookupDoesNotOverwriteNewerResult() async throws {
        let store = SessionStore.shared
        store.setClaudeSessionNameResolverForTesting { processId, _, _ in
            if processId == 4248 {
                Thread.sleep(forTimeInterval: 0.3)
                return "old-name"
            }
            return "new-name"
        }
        let sessionId = "claude-stale-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: 4248
        ))
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "next",
            claudeProcessId: 4249
        ))

        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(session.claudeSessionName, "new-name")
    }

    func testProcessRejectsProcessIdsThatDoNotFitInPid() {
        let store = SessionStore.shared
        var resolvedProcessIds: [pid_t] = []
        store.setHostBundleIdentifierResolverForTesting { processId in
            resolvedProcessIds.append(processId)
            return "com.t3tools.t3code"
        }
        defer { store.resetHostBundleIdentifierResolverForTesting() }
        let outOfRangeProcessId = Int(Int32.max) + 1

        let codexSession = store.process(makeEvent(
            sessionId: "oversized-codex-pid-\(UUID().uuidString)",
            provider: .codex,
            event: .sessionStarted,
            status: "waiting_for_input",
            codexProcessId: outOfRangeProcessId
        ))
        let claudeSession = store.process(makeEvent(
            sessionId: "oversized-claude-pid-\(UUID().uuidString)",
            event: .sessionStarted,
            status: "waiting_for_input",
            claudeProcessId: outOfRangeProcessId
        ))

        XCTAssertNil(codexSession.codexProcessId)
        XCTAssertNil(claudeSession.claudeProcessId)
        XCTAssertNil(codexSession.hostBundleIdentifier)
        XCTAssertNil(claudeSession.hostBundleIdentifier)
        XCTAssertTrue(resolvedProcessIds.isEmpty)
    }

    func testProcessClearsHostBundleIdentifierWhenNewProcessHasNoSupportedHost() {
        let store = SessionStore.shared
        store.setHostBundleIdentifierResolverForTesting { processId in
            processId == 42 ? "com.t3tools.t3code" : nil
        }
        defer { store.resetHostBundleIdentifierResolverForTesting() }
        let sessionId = "host-migration-\(UUID().uuidString)"

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .sessionStarted,
            status: "waiting_for_input",
            codexProcessId: 42
        ))
        XCTAssertEqual(session.hostBundleIdentifier, "com.t3tools.t3code")

        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            event: .stop,
            status: "waiting_for_input",
            codexProcessId: 43
        ))

        XCTAssertNil(session.hostBundleIdentifier)
    }

    func testUserPromptStoresImageAttachments() {
        let store = SessionStore.shared
        let attachment = UserPromptImageAttachment(
            displayName: "screenshot.png",
            path: "/tmp/screenshot.png"
        )

        let session = store.process(makeEvent(
            sessionId: "image-attachment-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "look at this",
            userPromptHasAttachments: true,
            userPromptImageAttachments: [attachment]
        ))

        XCTAssertEqual(session.lastUserPrompt, "look at this")
        XCTAssertEqual(session.lastUserPromptImageAttachments, [attachment])
    }

    func testPermissionRequestForAskUserQuestionUsesProvidedOptions() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-permission-\(UUID().uuidString)",
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "What do you mean by \"toll permissions prompt\"?",
                        "header": "Intent",
                        "options": [
                            [
                                "label": "Trigger a tool permission prompt",
                                "description": "Run a command that requires your approval",
                            ],
                            [
                                "label": "Configure tool permissions",
                                "description": "Edit Claude settings",
                            ],
                            [
                                "label": "Chat about this",
                            ],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, 1)
        XCTAssertEqual(session.pendingQuestions[0].header, "Intent")
        XCTAssertEqual(
            session.pendingQuestions[0].question,
            "What do you mean by \"toll permissions prompt\"?"
        )
        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            [
                "Trigger a tool permission prompt",
                "Configure tool permissions",
                "Chat about this",
                "Type something",
            ]
        )
        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.description),
            [
                "Run a command that requires your approval",
                "Edit Claude settings",
                nil,
                nil,
            ]
        )
    }

    func testPreToolUseForAskUserQuestionUsesProvidedOptionsAndFreeTextChoice() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-pretool-\(UUID().uuidString)",
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "header": "Path",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(session.task, .waiting)
        XCTAssertEqual(session.pendingQuestions.count, 1)
        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            ["Fast", "Careful", PendingQuestion.freeTextOptionLabel]
        )
    }

    func testAskUserQuestionDoesNotDuplicateProvidedFreeTextOption() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-free-text-dedupe-\(UUID().uuidString)",
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Type something"],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            ["Fast", "Type something"]
        )
    }

    func testAskUserQuestionNormalizesProvidedFreeTextOptionLabel() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "ask-user-question-free-text-normalize-\(UUID().uuidString)",
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Type something."],
                        ],
                    ],
                ]),
            ]
        ))

        XCTAssertEqual(
            session.pendingQuestions[0].options.map(\.label),
            ["Fast", PendingQuestion.freeTextOptionLabel]
        )
    }

    func testAgentMovingOnReleasesTheUnansweredPermissionWait() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-answered-in-terminal-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "tool-bash"
        )
        let hookWaitTimeout: TimeInterval = 5
        let releaseDeadline: TimeInterval = 1
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolUseId: "tool-bash",
            toolInput: ["command": AnyCodable("ls")],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        // The user answered in the terminal, so Claude ran the tool without notchi's reply.
        _ = store.process(makeEvent(
            sessionId: sessionId,
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolUseId: "tool-bash"
        ))
        let released = await waitUntil(timeout: releaseDeadline) {
            !HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        _ = await responseTask.value

        XCTAssertTrue(released)
    }

    func testAbandoningARegisteredRequestBeforeItsWaitStartsEndsTheWaitPromptly() async {
        let broker = HookInteractionResponseBroker.shared
        let requestId = "abandon-before-wait-\(UUID().uuidString)"
        let hookWaitTimeout: TimeInterval = 5
        let releaseDeadline: Duration = .seconds(1)

        broker.registerRequest(requestId)
        broker.abandonWait(requestId: requestId)
        // Date would also count time the Mac spends asleep mid-test.
        let waitStartedAt = SuspendingClock.now
        _ = await Task.detached {
            broker.waitForResponse(requestId: requestId, timeout: hookWaitTimeout)
        }.value
        let waitDuration = waitStartedAt.duration(to: .now)

        XCTAssertLessThan(waitDuration, releaseDeadline)
    }

    func testSubmittingAfterARequestWasAbandonedIsRefused() async {
        let broker = HookInteractionResponseBroker.shared
        let requestId = "submit-after-abandon-\(UUID().uuidString)"
        // Registered but not yet waited on, so only the abandon can make the submit fail.
        broker.registerRequest(requestId)

        broker.abandonWait(requestId: requestId)
        let accepted = broker.submitResponse(Data("{}".utf8), for: requestId)
        _ = await Task.detached { broker.waitForResponse(requestId: requestId, timeout: 1) }.value

        XCTAssertFalse(accepted)
    }

    func testAbandoningAWaitAfterItWasAnsweredStillDeliversTheAnswer() async {
        let broker = HookInteractionResponseBroker.shared
        let requestId = "abandon-after-answer-\(UUID().uuidString)"
        let answer = Data(#"{"decision":"allow"}"#.utf8)
        let responseTask = Task.detached {
            broker.waitForResponse(requestId: requestId, timeout: 1)
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            broker.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered, "precondition: the hook is waiting for an answer")

        broker.submitResponse(answer, for: requestId)
        broker.abandonWait(requestId: requestId)
        let delivered = await responseTask.value

        XCTAssertEqual(delivered, answer)
    }

    func testAnswerPendingQuestionSubmitsClaudePreToolUseResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-answer-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let updatedInput = try XCTUnwrap(hookOutput["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])
        let questions = try XCTUnwrap(updatedInput["questions"] as? [[String: Any]])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(hookOutput["permissionDecision"] as? String, "allow")
        XCTAssertEqual(answers, ["Which path?": "Careful"])
        XCTAssertEqual(questions.first?["question"] as? String, "Which path?")
        XCTAssertEqual((questions.first?["options"] as? [[String: Any]])?.count, 2)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testAnswerPendingQuestionsSubmitsAllAnswersTogether() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-multi-answer-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                    [
                        "question": "Which target?",
                        "options": [
                            ["label": "Production"],
                            ["label": "Staging"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))
        XCTAssertFalse(session.pendingQuestions.isEmpty)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1, 1: 0]
        ))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let updatedInput = try XCTUnwrap(hookOutput["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])
        let questions = try XCTUnwrap(updatedInput["questions"] as? [[String: Any]])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(hookOutput["permissionDecision"] as? String, "allow")
        XCTAssertEqual(answers, [
            "Which path?": "Careful",
            "Which target?": "Production",
        ])
        XCTAssertEqual(questions.count, 2)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testAnswerPendingQuestionsSubmitsCustomTextAnswers() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-custom-answer-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                            ["label": "Careful"],
                        ],
                    ],
                    [
                        "question": "Which target?",
                        "options": [
                            ["label": "Production"],
                            ["label": "Staging"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1],
            customAnswersByQuestion: [1: "  Local sandbox  "]
        ))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let updatedInput = try XCTUnwrap(hookOutput["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])

        XCTAssertEqual(answers, [
            "Which path?": "Careful",
            "Which target?": "Local sandbox",
        ])
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testCancelPendingQuestionSubmitsClaudePreToolUseDenyResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-cancel-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.cancelPendingQuestion(in: session.sessionKey))

        let maybeResponseData = await responseTask.value
        let responseData = try XCTUnwrap(maybeResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(hookOutput["permissionDecision"] as? String, "deny")
        XCTAssertEqual(hookOutput["permissionDecisionReason"] as? String, "Question canceled by user.")
        XCTAssertNil(hookOutput["updatedInput"])
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testCancelPendingQuestionWithoutResponseContextClearsLocalQuestion() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "permission-question-cancel-\(UUID().uuidString)",
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("sysctl -n hw.ncpu"),
                "description": AnyCodable("Print CPU core count"),
            ]
        ))

        XCTAssertFalse(session.pendingQuestions.isEmpty)
        XCTAssertTrue(store.cancelPendingQuestion(in: session.sessionKey))
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .idle)
    }

    func testCodexPermissionRequestUsesJustificationAsQuestionText() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "codex-permission-question-\(UUID().uuidString)",
            provider: .codex,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("psd"),
                "justification": AnyCodable("Do you want to allow a permission-request test command for `psd` in the current workspace?"),
            ]
        ))

        XCTAssertEqual(
            session.pendingQuestions.first?.question,
            "Do you want to allow a permission-request test command for `psd` in the current workspace?"
        )
        XCTAssertEqual(session.pendingQuestions.first?.options.map(\.label), ["Yes", "No"])
        XCTAssertNil(session.pendingQuestionResponseContext)
    }

    func testAnswerPermissionRequestSubmitsAllowResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-allow-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("npm test"),
                "description": AnyCodable("Run tests"),
            ],
            interactionRequestId: requestId
        ))
        XCTAssertEqual(session.pendingQuestions.first?.options.map(\.label), ["Yes", "No"])

        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 0]
        ))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])
        let updatedInput = try XCTUnwrap(decision["updatedInput"] as? [String: Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PermissionRequest")
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        XCTAssertEqual(updatedInput["command"] as? String, "npm test")
        XCTAssertNil(decision["updatedPermissions"])
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testAnswerPermissionRequestCanSubmitRememberedAllowResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-remember-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("npm test"),
            ],
            permissionSuggestions: [
                AnyCodable([
                    "type": "addRules",
                    "rules": [["toolName": "Bash", "ruleContent": "npm test"]],
                    "behavior": "allow",
                    "destination": "localSettings",
                ]),
            ],
            interactionRequestId: requestId
        ))
        XCTAssertEqual(
            session.pendingQuestions.first?.options.map(\.label),
            ["Yes", "Yes, and don't ask again", "No"]
        )

        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])
        let updatedPermissions = try XCTUnwrap(decision["updatedPermissions"] as? [[String: Any]])
        let permissionUpdate = try XCTUnwrap(updatedPermissions.first)
        let rules = try XCTUnwrap(permissionUpdate["rules"] as? [[String: Any]])

        XCTAssertEqual(decision["behavior"] as? String, "allow")
        XCTAssertEqual(permissionUpdate["destination"] as? String, "localSettings")
        XCTAssertEqual(rules.first?["toolName"] as? String, "Bash")
        XCTAssertEqual(rules.first?["ruleContent"] as? String, "npm test")
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testAnswerPermissionRequestSubmitsDenyResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-deny-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("rm -rf node_modules"),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])

        XCTAssertEqual(decision["behavior"] as? String, "deny")
        XCTAssertEqual(decision["message"] as? String, "User denied this action.")
        XCTAssertEqual(decision["interrupt"] as? Bool, false)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
    }

    func testCancelPendingPermissionRequestSubmitsDenyResponse() async throws {
        let store = SessionStore.shared
        let sessionId = "permission-request-cancel-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolUseId: "permission-\(UUID().uuidString)"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .permissionRequest,
            status: "waiting_for_input",
            tool: "Bash",
            toolInput: [
                "command": AnyCodable("npm test"),
            ],
            interactionRequestId: requestId
        ))
        let responseTask = Task.detached {
            HookInteractionResponseBroker.shared.waitForResponse(
                requestId: requestId,
                timeout: 1
            )
        }
        let responseWaiterRegistered = await waitUntil(timeout: 1) {
            HookInteractionResponseBroker.shared.isWaitingForResponse(requestId: requestId)
        }
        XCTAssertTrue(responseWaiterRegistered)

        XCTAssertTrue(store.cancelPendingQuestion(in: session.sessionKey))

        let awaitedResponseData = await responseTask.value
        let responseData = try XCTUnwrap(awaitedResponseData)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])

        XCTAssertEqual(decision["behavior"] as? String, "deny")
        XCTAssertEqual(decision["message"] as? String, "User denied this action.")
        XCTAssertEqual(decision["interrupt"] as? Bool, false)
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .working)
    }

    func testRememberedPermissionResponseRequiresPermissionSuggestion() {
        XCTAssertNil(HookInteractionResponse.makePermissionRequestResponse(
            decision: .allowAndRemember,
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolInput: nil,
            permissionSuggestions: nil
        ))
    }

    func testAskUserQuestionPermissionRequestResponseUsesDecisionShapeAndPreservesNulls() throws {
        let responseData = try XCTUnwrap(HookInteractionResponse.makeAskUserQuestionResponse(
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue,
            toolInput: [
                "metadata": AnyCodable([
                    "nullValue": NSNull(),
                    "list": [NSNull(), "kept"],
                ]),
            ],
            answers: ["Which path?": "Careful"]
        ))
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])
        let updatedInput = try XCTUnwrap(decision["updatedInput"] as? [String: Any])
        let answers = try XCTUnwrap(updatedInput["answers"] as? [String: String])
        let metadata = try XCTUnwrap(updatedInput["metadata"] as? [String: Any])
        let list = try XCTUnwrap(metadata["list"] as? [Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PermissionRequest")
        XCTAssertNil(hookOutput["permissionDecision"])
        XCTAssertEqual(decision["behavior"] as? String, "allow")
        XCTAssertEqual(answers, ["Which path?": "Careful"])
        XCTAssertTrue(metadata["nullValue"] is NSNull)
        XCTAssertTrue(list.first is NSNull)
        XCTAssertEqual(list.last as? String, "kept")
    }

    func testAskUserQuestionPermissionRequestCancellationUsesDecisionDenyShape() throws {
        let responseData = try XCTUnwrap(HookInteractionResponse.makeAskUserQuestionCancellationResponse(
            hookEventName: NormalizedAgentEvent.permissionRequest.rawValue
        ))
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        let hookOutput = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        let decision = try XCTUnwrap(hookOutput["decision"] as? [String: Any])

        XCTAssertEqual(hookOutput["hookEventName"] as? String, "PermissionRequest")
        XCTAssertNil(hookOutput["permissionDecision"])
        XCTAssertEqual(decision["behavior"] as? String, "deny")
        XCTAssertEqual(decision["message"] as? String, "Question canceled by user.")
        XCTAssertEqual(decision["interrupt"] as? Bool, false)
    }

    func testAnswerPendingQuestionClearsStaleQuestionWhenBrokerAlreadyTimedOut() {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-stale-\(UUID().uuidString)"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: HookInteractionRequest.id(
                provider: .claude,
                rawSessionId: sessionId,
                hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
                toolUseId: "tool-ask"
            )
        ))

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 0]
        ))
        XCTAssertTrue(session.pendingQuestions.isEmpty)
        XCTAssertEqual(session.task, .idle)
    }

    func testFreeTextPendingQuestionOptionDoesNotSubmitResponse() {
        let store = SessionStore.shared
        let sessionId = "ask-user-question-free-text-no-submit-\(UUID().uuidString)"
        let requestId = HookInteractionRequest.id(
            provider: .claude,
            rawSessionId: sessionId,
            hookEventName: NormalizedAgentEvent.preToolUse.rawValue,
            toolUseId: "tool-ask"
        )
        let session = store.process(makeEvent(
            sessionId: sessionId,
            event: .preToolUse,
            status: "running_tool",
            tool: "AskUserQuestion",
            toolUseId: "tool-ask",
            toolInput: [
                "questions": AnyCodable([
                    [
                        "question": "Which path?",
                        "options": [
                            ["label": "Fast"],
                        ],
                    ],
                ]),
            ],
            interactionRequestId: requestId
        ))

        XCTAssertFalse(store.answerPendingQuestions(
            in: session.sessionKey,
            selectedOptionIndexesByQuestion: [0: 1]
        ))
        XCTAssertFalse(session.pendingQuestions.isEmpty)
    }

    func testPreToolUseAskUserQuestionDoesNotProduceInteractionId() throws {
        func envelope(toolUseId: String?) throws -> AgentHookEnvelope {
            var payload: [String: Any] = [
                "provider": "claude",
                "session_id": "ask-user-question-tui-first",
                "cwd": "/tmp",
                "event": "PreToolUse",
                "status": "running_tool",
                "tool": "AskUserQuestion",
                "tool_input": [
                    "questions": [
                        [
                            "question": "Which path?",
                            "options": [["label": "Fast"]],
                        ],
                    ],
                ],
            ]
            if let toolUseId {
                payload["tool_use_id"] = toolUseId
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            return try JSONDecoder().decode(AgentHookEnvelope.self, from: data)
        }

        XCTAssertNil(HookInteractionRequest.id(for: try envelope(toolUseId: nil)))
        XCTAssertNil(HookInteractionRequest.id(for: try envelope(toolUseId: "toolu_present")))
    }

    func testPermissionRequestInteractionIdDoesNotRequireToolUseId() throws {
        let payload: [String: Any] = [
            "provider": "claude",
            "session_id": "permission-request-id",
            "cwd": "/tmp",
            "event": "PermissionRequest",
            "status": "waiting_for_input",
            "tool": "Bash",
            "tool_input": [
                "command": "npm test",
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let envelope = try JSONDecoder().decode(AgentHookEnvelope.self, from: data)

        let requestId = try XCTUnwrap(HookInteractionRequest.id(for: envelope))

        XCTAssertTrue(requestId.hasPrefix("claude:permission-request-id:PermissionRequest:"))
    }

    func testDisplaySessionNumbersRenumberAfterDismissal() {
        let store = SessionStore.shared
        let cwd = "/tmp/notchi"

        let first = store.process(makeEvent(
            sessionId: "renumber-1-\(UUID().uuidString)",
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "one"
        ))
        let second = store.process(makeEvent(
            sessionId: "renumber-2-\(UUID().uuidString)",
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "two"
        ))
        let third = store.process(makeEvent(
            sessionId: "renumber-3-\(UUID().uuidString)",
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "three"
        ))

        XCTAssertEqual(store.displaySessionNumber(for: first), 1)
        XCTAssertEqual(store.displaySessionNumber(for: second), 2)
        XCTAssertEqual(store.displaySessionNumber(for: third), 3)

        store.dismissSession(first.sessionKey)
        store.dismissSession(second.sessionKey)

        XCTAssertEqual(store.displaySessionNumber(for: third), 1)
        XCTAssertEqual(store.displaySessionLabel(for: third), "notchi #1")
        XCTAssertEqual(store.displayTitle(for: third), "notchi #1 - three")
    }

    func testMixedProvidersShareProjectNumberingAndAvoidIdentityCollisions() {
        let store = SessionStore.shared
        let cwd = "/tmp/notchi"

        let claude = store.process(makeEvent(
            sessionId: "shared-session",
            provider: .claude,
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "claude"
        ))
        let codex = store.process(makeEvent(
            sessionId: "shared-session",
            provider: .codex,
            cwd: cwd,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "codex"
        ))

        XCTAssertNotEqual(claude.id, codex.id)
        XCTAssertEqual(store.displaySessionNumber(for: claude), 1)
        XCTAssertEqual(store.displaySessionNumber(for: codex), 2)
        XCTAssertEqual(store.displaySessionLabel(for: claude), "notchi #1")
        XCTAssertEqual(store.displaySessionLabel(for: codex), "notchi #2")
        XCTAssertNotNil(store.sessions[claude.sessionKey])
        XCTAssertNotNil(store.sessions[codex.sessionKey])
    }

    func testCodexDisplayTitlePrefersCodexThreadTitle() {
        let store = SessionStore.shared
        store.setCodexMetadataResolverForTesting { transcriptPath in
            transcriptPath == "/tmp/rollout.jsonl"
                ? CodexThreadMetadata(title: "Review uncommitted changes", archived: false)
                : nil
        }

        let session = store.process(makeEvent(
            sessionId: "codex-title-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: "/tmp/rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))

        XCTAssertEqual(session.codexTranscriptPath, "/tmp/rollout.jsonl")
        XCTAssertFalse(session.codexArchived)
        XCTAssertNil(session.codexTitle)

        _ = store.refreshCodexThreadMetadataForTesting()

        XCTAssertEqual(session.codexTitle, "Review uncommitted changes")
        XCTAssertEqual(store.displayTitle(for: session), "notchi #1 - Review uncommitted changes")
    }

    func testRefreshCodexThreadMetadataReturnsArchivedSessionsAndUpdatesTitle() {
        let store = SessionStore.shared
        let transcriptPath = "/tmp/archived-rollout.jsonl"
        store.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Initial title", archived: false)
        }

        let session = store.process(makeEvent(
            sessionId: "codex-archived-title-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))

        store.setCodexMetadataResolverForTesting { path in
            path == transcriptPath
                ? CodexThreadMetadata(title: "Archived title", archived: true)
                : nil
        }

        let archivedSessions = store.refreshCodexThreadMetadataForTesting()

        XCTAssertEqual(archivedSessions.map(\.sessionKey), [session.sessionKey])
        XCTAssertEqual(session.codexTitle, "Archived title")
        XCTAssertTrue(session.codexArchived)
    }

    func testRefreshCodexThreadMetadataReturnsDeletedSessionsOnceThreadAndTranscriptAreGone() {
        let store = SessionStore.shared
        let transcriptPath = "/tmp/deleted-rollout.jsonl"
        store.setCodexTranscriptExistsForTesting { _ in true }
        store.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Deleted chat", archived: false)
        }

        let session = store.process(makeEvent(
            sessionId: "codex-deleted-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))
        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [])

        store.setCodexMetadataResolverForTesting { _ in nil }
        store.setCodexTranscriptExistsForTesting { _ in false }

        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [session.sessionKey])
    }

    func testRefreshCodexThreadMetadataKeepsSessionWhenThreadRowMissingButTranscriptExists() {
        let store = SessionStore.shared
        store.setCodexTranscriptExistsForTesting { _ in true }
        store.setCodexMetadataResolverForTesting { _ in
            CodexThreadMetadata(title: "Live chat", archived: false)
        }

        _ = store.process(makeEvent(
            sessionId: "codex-row-missing-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: "/tmp/row-missing-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "raw prompt"
        ))
        _ = store.refreshCodexThreadMetadataForTesting()

        store.setCodexMetadataResolverForTesting { _ in nil }

        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [])
    }

    func testRefreshCodexThreadMetadataKeepsUnresolvedNewSessionWithoutTranscript() {
        let store = SessionStore.shared
        store.setCodexTranscriptExistsForTesting { _ in false }
        store.setCodexMetadataResolverForTesting { _ in nil }

        _ = store.process(makeEvent(
            sessionId: "codex-new-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: "/tmp/new-rollout.jsonl",
            event: .sessionStarted,
            status: "waiting_for_input"
        ))

        XCTAssertEqual(store.refreshCodexThreadMetadataForTesting().map(\.sessionKey), [])
    }

    func testCodexThreadMetadataResolverMatchesLiteralRolloutPathFromSQLiteOutput() {
        let separator = "\u{1F}"
        let transcriptPath = "/tmp/notchi'; DROP TABLE threads; --/rollout.jsonl"
        let output = [
            ["other", "/tmp/other.jsonl", "4F74686572", "0"].joined(separator: separator),
            ["thread-1", transcriptPath, "526576696577", "0"].joined(separator: separator),
        ].joined(separator: "\n")

        let metadata = CodexThreadMetadataResolver.metadata(
            fromSQLiteOutput: output,
            matchingTranscriptPath: transcriptPath
        )

        XCTAssertEqual(metadata, CodexThreadMetadata(title: "Review", archived: false))
    }

    func testCodexThreadMetadataResolverFallsBackToThreadIdFromTranscriptFilename() {
        let separator = "\u{1F}"
        let threadId = "123e4567-e89b-12d3-a456-426614174000"
        let transcriptPath = "/tmp/rollout-\(threadId).jsonl"
        let output = [
            threadId,
            "/tmp/renamed-rollout.jsonl",
            "4172636869766564",
            "1",
        ].joined(separator: separator)

        let metadata = CodexThreadMetadataResolver.metadata(
            fromSQLiteOutput: output,
            matchingTranscriptPath: transcriptPath
        )

        XCTAssertEqual(metadata, CodexThreadMetadata(title: "Archived", archived: true))
    }

    func testCodexThreadMetadataResolverQueryFiltersByEscapedRolloutPathAndThreadId() {
        let threadId = "123e4567-e89b-12d3-a456-426614174000"
        let transcriptPath = "/tmp/it's-rollout-\(threadId).jsonl"

        let query = CodexThreadMetadataResolver.threadsQuery(matchingTranscriptPaths: [transcriptPath])

        XCTAssertEqual(
            query,
            "SELECT id, rollout_path, hex(title), archived FROM threads " +
                "WHERE rollout_path IN ('/tmp/it''s-rollout-\(threadId).jsonl') OR id IN ('\(threadId)');"
        )
    }

    func testCodexThreadMetadataResolverQueryWithoutDerivableThreadIdFiltersByPathOnly() {
        let query = CodexThreadMetadataResolver.threadsQuery(matchingTranscriptPaths: ["/tmp/rollout.jsonl"])

        XCTAssertEqual(
            query,
            "SELECT id, rollout_path, hex(title), archived FROM threads " +
                "WHERE rollout_path IN ('/tmp/rollout.jsonl');"
        )
    }

    func testCodexThreadMetadataResolverQueryFiltersAllRequestedPathsInOneStatement() {
        let threadId = "123e4567-e89b-12d3-a456-426614174000"
        let withThreadId = "/tmp/rollout-\(threadId).jsonl"
        let withoutThreadId = "/tmp/plain-rollout.jsonl"

        let query = CodexThreadMetadataResolver.threadsQuery(
            matchingTranscriptPaths: [withThreadId, withoutThreadId]
        )

        XCTAssertEqual(
            query,
            "SELECT id, rollout_path, hex(title), archived FROM threads " +
                "WHERE rollout_path IN ('/tmp/rollout-\(threadId).jsonl', '/tmp/plain-rollout.jsonl') " +
                "OR id IN ('\(threadId)');"
        )
    }

    func testCodexThreadMetadataResolverMatchesMultiplePathsFromSingleSQLiteOutput() {
        let separator = "\u{1F}"
        let reviewPath = "/tmp/review-rollout.jsonl"
        let archivedPath = "/tmp/archived-rollout.jsonl"
        let unmatchedPath = "/tmp/missing-rollout.jsonl"
        let output = [
            ["thread-1", reviewPath, "526576696577", "0"].joined(separator: separator),
            ["thread-2", archivedPath, "4172636869766564", "1"].joined(separator: separator),
        ].joined(separator: "\n")

        let metadataByPath = CodexThreadMetadataResolver.metadata(
            fromSQLiteOutput: output,
            matchingTranscriptPaths: [reviewPath, archivedPath, unmatchedPath]
        )

        XCTAssertEqual(metadataByPath, [
            reviewPath: CodexThreadMetadata(title: "Review", archived: false),
            archivedPath: CodexThreadMetadata(title: "Archived", archived: true),
        ])
    }

    func testRefreshCodexThreadMetadataResolvesAllSessionsInOneBatch() {
        final class BatchRecorder: @unchecked Sendable {
            var batches: [[String]] = []
        }

        let store = SessionStore.shared
        let firstPath = "/tmp/batch-first-rollout.jsonl"
        let secondPath = "/tmp/batch-second-rollout.jsonl"

        let firstSession = store.process(makeEvent(
            sessionId: "codex-batch-first-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: firstPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "first"
        ))
        let secondSession = store.process(makeEvent(
            sessionId: "codex-batch-second-\(UUID().uuidString)",
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: secondPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second"
        ))

        let recorder = BatchRecorder()
        store.setCodexMetadataBatchResolverForTesting { transcriptPaths in
            recorder.batches.append(transcriptPaths)
            return [
                firstPath: CodexThreadMetadata(title: "First title", archived: false),
                secondPath: CodexThreadMetadata(title: "Second title", archived: false),
            ]
        }

        _ = store.refreshCodexThreadMetadataForTesting()

        XCTAssertEqual(recorder.batches.count, 1)
        XCTAssertEqual(Set(recorder.batches.first ?? []), [firstPath, secondPath])
        XCTAssertEqual(firstSession.codexTitle, "First title")
        XCTAssertEqual(secondSession.codexTitle, "Second title")
    }

    func testCodexCompactionSignalResolverParsesLatestTokenLimitLogRow() {
        let separator = "\u{1F}"
        let threadId = "11111111-1111-1111-1111-111111111111"
        let timestamp: TimeInterval = 1_775_000_000
        let nanoseconds = 250_000_000
        let body = """
        session_loop{thread_id=thread}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=256300 estimated_token_count=Some(177642) auto_compact_limit=244800 token_limit_reached=true model_needs_follow_up=true has_pending_input=false needs_follow_up=true
        """
        let output = "\(threadId)\(separator)\(Int(timestamp))\(separator)\(nanoseconds)\(separator)\(body)"

        let signal = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)[threadId]

        XCTAssertEqual(signal?.observedAt, Date(timeIntervalSince1970: timestamp + 0.25))
        XCTAssertEqual(signal?.totalUsageTokens, 256300)
        XCTAssertEqual(signal?.estimatedTokenCount, 177642)
        XCTAssertEqual(signal?.autoCompactLimit, 244800)
        XCTAssertEqual(signal?.tokenLimitReached, true)
    }

    func testCodexCompactionSignalResolverDoesNotMatchPrefixedFields() {
        let separator = "\u{1F}"
        let threadId = "11111111-1111-1111-1111-111111111111"
        let timestamp: TimeInterval = 1_775_000_000
        let body = """
        session_loop{thread_id=thread}:turn:run_turn: post sampling token usage turn_id=turn prefix_total_usage_tokens=1 total_usage_tokens=256300 prefix_auto_compact_limit=2 auto_compact_limit=244800 prefix_token_limit_reached=false token_limit_reached=true
        """
        let output = "\(threadId)\(separator)\(Int(timestamp))\(separator)0\(separator)\(body)"

        let signal = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)[threadId]

        XCTAssertEqual(signal?.totalUsageTokens, 256_300)
        XCTAssertEqual(signal?.autoCompactLimit, 244_800)
        XCTAssertEqual(signal?.tokenLimitReached, true)
    }

    func testCodexCompactionSignalResolverParsesBatchedThreadRows() {
        let separator = "\u{1F}"
        let firstThreadId = "11111111-1111-1111-1111-111111111111"
        let secondThreadId = "22222222-2222-2222-2222-222222222222"
        let firstBody = """
        session_loop{thread_id=\(firstThreadId)}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=256300 estimated_token_count=Some(177642) auto_compact_limit=244800 token_limit_reached=true
        """
        let secondBody = """
        session_loop{thread_id=\(secondThreadId)}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=20000 estimated_token_count=Some(18000) auto_compact_limit=244800 token_limit_reached=false
        """
        let output = [
            "\(firstThreadId)\(separator)1775000000\(separator)250000000\(separator)\(firstBody)",
            "\(secondThreadId)\(separator)1775000001\(separator)0\(separator)\(secondBody)",
        ].joined(separator: "\n")

        let signals = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)

        XCTAssertEqual(signals[firstThreadId]?.tokenLimitReached, true)
        XCTAssertEqual(signals[firstThreadId]?.totalUsageTokens, 256_300)
        XCTAssertEqual(signals[secondThreadId]?.tokenLimitReached, false)
        XCTAssertEqual(signals[secondThreadId]?.totalUsageTokens, 20_000)
    }

    func testCodexCompactionSignalResolverIgnoresMalformedThreadIdsFromSQLiteOutput() {
        let separator = "\u{1F}"
        let body = """
        session_loop{thread_id=not-a-uuid}:turn:run_turn: post sampling token usage turn_id=turn total_usage_tokens=256300 estimated_token_count=Some(177642) auto_compact_limit=244800 token_limit_reached=true
        """
        let output = "not-a-uuid\(separator)1775000000\(separator)0\(separator)\(body)"

        let signals = CodexCompactionSignalResolver.latestSignals(fromSQLiteOutput: output)

        XCTAssertTrue(signals.isEmpty)
    }

    func testRefreshCodexCompactionSignalsMarksCurrentProcessingCodexSessionCompacting() {
        let store = SessionStore.shared
        let sessionId = "codex-compact-\(UUID().uuidString)"
        let transcriptPath = "/tmp/compact-rollout.jsonl"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        let observedAt = Date()
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            guard threadIds.contains(sessionId) else { return [:] }
            return [
                sessionId: CodexCompactionSignal(
                    observedAt: observedAt,
                    totalUsageTokens: 256_300,
                    estimatedTokenCount: 177_642,
                    autoCompactLimit: 244_800,
                    tokenLimitReached: true
                )
            ]
        }

        store.refreshCodexCompactionSignalsForTesting()

        XCTAssertEqual(session.codexCompactionSignal?.totalUsageTokens, 256_300)
        XCTAssertEqual(session.task, .compacting)
    }

    func testCodexCompactionSignalRequestsSkipIdleCodexSessions() {
        let store = SessionStore.shared
        let processingSessionId = "codex-compact-processing-\(UUID().uuidString)"
        let idleSessionId = "codex-compact-idle-\(UUID().uuidString)"
        let expectedSessionKeys = [ProviderSessionKey(provider: .codex, rawSessionId: processingSessionId)]
        _ = store.process(makeEvent(
            sessionId: processingSessionId,
            provider: .codex,
            transcriptPath: "/tmp/compact-processing-rollout.jsonl",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        _ = store.process(makeEvent(
            sessionId: idleSessionId,
            provider: .codex,
            transcriptPath: "/tmp/compact-idle-rollout.jsonl",
            event: .stop,
            status: "waiting_for_input"
        ))

        XCTAssertEqual(store.codexCompactionSignalRequests().map(\.sessionKey), expectedSessionKeys)
    }

    func testActiveCodexCompactionSignalPreventsWorkingEventFlicker() {
        let store = SessionStore.shared
        let sessionId = "codex-compact-no-flicker-\(UUID().uuidString)"
        let transcriptPath = "/tmp/compact-no-flicker-rollout.jsonl"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        let compactingSignal = CodexCompactionSignal(
            observedAt: Date(),
            totalUsageTokens: 256_300,
            estimatedTokenCount: 177_642,
            autoCompactLimit: 244_800,
            tokenLimitReached: true
        )
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            threadIds.contains(sessionId) ? [sessionId: compactingSignal] : [:]
        }

        store.refreshCodexCompactionSignalsForTesting()
        XCTAssertEqual(session.task, .compacting)

        _ = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .postToolUse,
            status: "processing",
            tool: "Bash",
            toolUseId: "tool-1"
        ))

        XCTAssertEqual(session.task, .compacting)
    }

    func testStaleCodexCompactionSignalDoesNotOverrideNewPrompt() {
        let store = SessionStore.shared
        let sessionId = "codex-stale-compact-\(UUID().uuidString)"
        let transcriptPath = "/tmp/stale-compact-rollout.jsonl"
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            guard threadIds.contains(sessionId) else { return [:] }
            return [
                sessionId: CodexCompactionSignal(
                    observedAt: Date(timeIntervalSince1970: 1),
                    totalUsageTokens: 256_300,
                    estimatedTokenCount: nil,
                    autoCompactLimit: 244_800,
                    tokenLimitReached: true
                )
            ]
        }

        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "new prompt"
        ))

        store.refreshCodexCompactionSignalsForTesting()

        XCTAssertNil(session.codexCompactionSignal)
        XCTAssertEqual(session.task, .working)
    }

    func testNewerNonLimitCodexCompactionSignalReturnsCompactingSessionToWorking() {
        let store = SessionStore.shared
        let sessionId = "codex-compact-clears-\(UUID().uuidString)"
        let transcriptPath = "/tmp/compact-clears-rollout.jsonl"
        let session = store.process(makeEvent(
            sessionId: sessionId,
            provider: .codex,
            cwd: "/tmp/notchi",
            transcriptPath: transcriptPath,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))
        let compactingSignal = CodexCompactionSignal(
            observedAt: Date(),
            totalUsageTokens: 256_300,
            estimatedTokenCount: 177_642,
            autoCompactLimit: 244_800,
            tokenLimitReached: true
        )
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            threadIds.contains(sessionId) ? [sessionId: compactingSignal] : [:]
        }

        store.refreshCodexCompactionSignalsForTesting()
        XCTAssertEqual(session.task, .compacting)

        let workingSignal = CodexCompactionSignal(
            observedAt: Date(),
            totalUsageTokens: 20_000,
            estimatedTokenCount: 18_000,
            autoCompactLimit: 244_800,
            tokenLimitReached: false
        )
        store.setCodexCompactionSignalResolverForTesting { threadIds in
            threadIds.contains(sessionId) ? [sessionId: workingSignal] : [:]
        }

        store.refreshCodexCompactionSignalsForTesting()

        XCTAssertEqual(session.task, .working)
    }

    func testPinnedSessionHoldsWhileOtherSessionsHaveNoNewerActivity() {
        let selected = SessionData(sessionId: "pinned-claude", provider: .claude, cwd: "/tmp/project")
        let selectedAt = Date(timeIntervalSince1970: 1_000)

        let pinned = SessionStore.pinnedSession(
            selected: selected,
            selectedAt: selectedAt,
            otherSessionActivities: [
                Date(timeIntervalSince1970: 900),
                Date(timeIntervalSince1970: 1_000),
            ]
        )

        XCTAssertEqual(pinned?.id, selected.id)
    }

    func testPinnedSessionReleasesWhenAnotherSessionActsAfterSelection() {
        let selected = SessionData(sessionId: "pinned-claude", provider: .claude, cwd: "/tmp/project")

        let pinned = SessionStore.pinnedSession(
            selected: selected,
            selectedAt: Date(timeIntervalSince1970: 1_000),
            otherSessionActivities: [Date(timeIntervalSince1970: 1_001)]
        )

        XCTAssertNil(pinned)
    }

    func testPinnedSessionRequiresBothSelectionAndTimestamp() {
        let session = SessionData(sessionId: "pinned-claude", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(
            SessionStore.pinnedSession(
                selected: nil,
                selectedAt: Date(timeIntervalSince1970: 1_000),
                otherSessionActivities: []
            )
        )
        XCTAssertNil(
            SessionStore.pinnedSession(
                selected: session,
                selectedAt: nil,
                otherSessionActivities: []
            )
        )
    }

    func testSelectionTimestampFollowsSelectAndClear() {
        let store = SessionStore.shared
        let session = store.process(makeEvent(
            sessionId: "select-stamp-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "hello"
        ))

        store.selectSession(session.sessionKey)
        XCTAssertNotNil(store.selectedAt)

        store.clearSelectedSession()
        XCTAssertNil(store.selectedAt)
    }

    func testLatestSessionHonorsSelectionPinUntilAnotherSessionActs() {
        let store = SessionStore.shared
        let first = store.process(makeEvent(
            sessionId: "pin-first-\(UUID().uuidString)",
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "first"
        ))
        let secondSessionId = "pin-second-\(UUID().uuidString)"
        let second = store.process(makeEvent(
            sessionId: secondSessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second"
        ))

        XCTAssertEqual(store.latestSession(excluding: nil)?.id, second.id)

        store.selectSession(first.sessionKey)
        XCTAssertEqual(store.latestSession(excluding: nil)?.id, first.id)

        _ = store.process(makeEvent(
            sessionId: secondSessionId,
            provider: .codex,
            event: .userPromptSubmitted,
            status: "processing",
            userPrompt: "second again"
        ))
        XCTAssertEqual(store.latestSession(excluding: nil)?.id, second.id)
    }

    private func makeEvent(
        sessionId: String,
        provider: AgentProvider = .claude,
        cwd: String = "/tmp",
        transcriptPath: String? = nil,
        event: NormalizedAgentEvent,
        status: String,
        userPrompt: String? = nil,
        userPromptHasAttachments: Bool = false,
        userPromptImageAttachments: [UserPromptImageAttachment] = [],
        tool: String? = nil,
        toolUseId: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        permissionSuggestions: [AnyCodable]? = nil,
        interactionRequestId: String? = nil,
        permissionMode: String? = nil,
        claudeProcessId: Int? = nil,
        claudeConfigDir: String? = nil,
        codexProcessId: Int? = nil,
        agentId: String? = nil,
        agentType: String? = nil,
        spawnedAgentId: String? = nil,
        runningSubagents: [RunningSubagent]? = nil
    ) -> HookEvent {
        HookEvent(
            provider: provider,
            rawSessionId: sessionId,
            transcriptPath: transcriptPath,
            cwd: cwd,
            event: event,
            status: status,
            tool: tool,
            toolInput: toolInput,
            toolUseId: toolUseId,
            userPrompt: userPrompt,
            userPromptHasAttachments: userPromptHasAttachments,
            userPromptImageAttachments: userPromptImageAttachments,
            permissionMode: permissionMode,
            permissionSuggestions: permissionSuggestions,
            interactive: true,
            claudeProcessId: claudeProcessId,
            claudeConfigDir: claudeConfigDir,
            codexProcessId: codexProcessId,
            interactionRequestId: interactionRequestId,
            agentId: agentId,
            agentType: agentType,
            spawnedAgentId: spawnedAgentId,
            runningSubagents: runningSubagents
        )
    }

    private func agentCall(
        sessionId: String,
        event: NormalizedAgentEvent,
        toolUseId: String,
        type: String,
        description: String,
        spawnedAgentId: String? = nil
    ) -> HookEvent {
        makeEvent(
            sessionId: sessionId,
            event: event,
            status: event == .preToolUse ? "running_tool" : "processing",
            tool: "Agent",
            toolUseId: toolUseId,
            toolInput: ["subagent_type": AnyCodable(type), "description": AnyCodable(description), "prompt": AnyCodable("Do it")],
            spawnedAgentId: spawnedAgentId
        )
    }

    private func subagentEvent(
        sessionId: String,
        event: NormalizedAgentEvent,
        agentId: String,
        agentType: String = "Explore",
        tool: String? = nil,
        toolUseId: String? = nil
    ) -> HookEvent {
        makeEvent(
            sessionId: sessionId,
            event: event,
            status: event == .permissionRequest || event == .subagentStop ? "waiting_for_input" : "running_tool",
            tool: tool,
            toolUseId: toolUseId,
            toolInput: tool == "Bash" ? ["command": AnyCodable("touch marker.txt")] : nil,
            agentId: agentId,
            agentType: agentType
        )
    }

    private func waitUntil(
        timeout: TimeInterval,
        pollIntervalNanoseconds: UInt64 = 10_000_000,
        condition: @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            if condition() {
                return true
            }

            try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        return condition()
    }
}

private nonisolated final class FirstCallGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    var hasClaimed: Bool { lock.withLock { claimed } }

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

private nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private nonisolated final class InvalidationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var values: [String] { lock.withLock { recorded } }
    func record(_ value: String) { lock.withLock { recorded.append(value) } }
}
