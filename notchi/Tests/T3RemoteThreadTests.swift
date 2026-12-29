import XCTest
@testable import notchi

final class T3RemoteThreadTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let beforeNow = "2027-01-15T07:59:00.000Z"
    private static let afterNow = "2027-01-15T08:01:00.000Z"

    // MARK: - What a thread is doing

    func testThreadIsWorkingWhileARunIsUnderWayOrQueued() {
        for status in ["preparing", "queued", "starting", "running", "waiting"] {
            XCTAssertEqual(makeThread(status: status).activity(at: Self.now), .working, status)
        }
    }

    func testThreadIsFinishedOnceItsRunIsOver() {
        for status in ["idle", "completed", "failed", "interrupted", "cancelled", "rolled_back"] {
            XCTAssertEqual(makeThread(status: status).activity(at: Self.now), .finished, status)
        }
    }

    func testThreadIsWorkingWhileABackgroundSubagentHoldsItsResult() {
        var thread = makeThread(status: "completed")
        thread.pendingBackgroundTasks = [.init(kind: "subagent")]

        XCTAssertEqual(thread.activity(at: Self.now), .working)
    }

    func testThreadWithACommandLeftRunningIsFinished() {
        var thread = makeThread(status: "completed")
        thread.pendingBackgroundTasks = [.init(kind: "command")]

        XCTAssertEqual(thread.activity(at: Self.now), .finished)
    }

    func testThreadIsWorkingWhileItWaitsForACommand() {
        var thread = makeThread(status: "completed")
        thread.pendingBackgroundTasks = [.init(kind: "command", awaited: true)]

        XCTAssertEqual(thread.activity(at: Self.now), .working)
    }

    func testThreadWithAnOpenRequestWaitsForTheUser() {
        for kind in ["command", "file-change", "user_input"] {
            var thread = makeThread(status: "running")
            thread.pendingRuntimeRequest = .init(kind: kind)

            XCTAssertEqual(thread.activity(at: Self.now), .waitingForUser, kind)
        }
    }

    func testAgentRenewingItsOwnSignInDoesNotWaitForTheUser() {
        var thread = makeThread(status: "running")
        thread.pendingRuntimeRequest = .init(kind: "auth_refresh")

        XCTAssertEqual(thread.activity(at: Self.now), .working)
    }

    func testBackgroundWorkOnlyTheUserCanFinishWaitsForTheUser() {
        var thread = makeThread(status: "completed")
        thread.pendingBackgroundTasks = [.init(kind: "command", needsUserAction: true)]

        XCTAssertEqual(thread.activity(at: Self.now), .waitingForUser)
    }

    func testArchivedThreadHasNoActivity() {
        var thread = makeThread(status: "running")
        thread.archivedAt = Self.beforeNow

        XCTAssertNil(thread.activity(at: Self.now))
    }

    func testSettledThreadHasNoActivityUntilItWorksAgain() {
        var finished = makeThread(status: "completed")
        finished.settledOverride = "settled"
        var working = makeThread(status: "running")
        working.settledOverride = "settled"

        XCTAssertNil(finished.activity(at: Self.now))
        XCTAssertEqual(working.activity(at: Self.now), .working)
    }

    func testSnoozedThreadHasNoActivityUntilItsTimeIsUp() {
        var snoozed = makeThread(status: "running")
        snoozed.snoozedUntil = Self.afterNow
        var awake = makeThread(status: "running")
        awake.snoozedUntil = Self.beforeNow

        XCTAssertNil(snoozed.activity(at: Self.now))
        XCTAssertEqual(awake.activity(at: Self.now), .working)
    }

    func testSnoozedThreadStillWaitsForTheUser() {
        var thread = makeThread(status: "running")
        thread.snoozedUntil = Self.afterNow
        thread.pendingRuntimeRequest = .init(kind: "command")

        XCTAssertEqual(thread.activity(at: Self.now), .waitingForUser)
    }

    func testRunThatAnsweredOneLineOfAMonitorHasNoResult() {
        var thread = makeThread(status: "completed")
        thread.latestRunBackgroundWake = true
        thread.pendingBackgroundTasks = [.init(taskId: "bash_1", kind: "monitor")]

        XCTAssertTrue(thread.endedWithoutResult)
    }

    func testRunThatFailedOverOneLineOfAMonitorHasAResult() {
        var thread = makeThread(status: "failed")
        thread.latestRunBackgroundWake = true
        thread.pendingBackgroundTasks = [.init(taskId: "bash_1", kind: "monitor")]

        XCTAssertFalse(thread.endedWithoutResult)
    }

    func testRunThatAnsweredNewsAboutAWatchedPullRequestHasAResult() {
        var thread = makeThread(status: "completed")
        thread.latestRunBackgroundWake = true
        thread.pendingBackgroundTasks = [.init(taskId: "pull-request-watch:github.com/acme/app#7", kind: "monitor")]

        XCTAssertFalse(thread.endedWithoutResult)
    }

    // MARK: - What it shows

    func testMascotMatchesTheKindOfAgentWhateverItsCopyIsCalled() {
        let expectedProviders: [String: AgentProvider?] = [
            "claudeAgent": .claude, "claudeAgent_work": .claude, "codex": .codex, "codex_personal_2": .codex, "cursor": nil,
        ]

        for (instance, expectedProvider) in expectedProviders {
            XCTAssertEqual(makeThread(agent: instance).provider, expectedProvider, instance)
        }
    }

    func testShowsTheNewestOpenPullRequest() {
        let expectedPullRequest = GitPullRequest(number: 2, url: "https://github.com/acme/app/pull/2")
        var thread = makeThread()
        thread.pullRequests = [pullRequest(1, state: "open"), pullRequest(2, state: "open"), pullRequest(3, state: "merged")]

        XCTAssertEqual(thread.info(environmentId: "env-mini").pullRequest, expectedPullRequest)
    }

    func testFallsBackToTheBranchsPullRequestWhenItsLinkedOneWasDismissed() {
        let expectedPullRequest = GitPullRequest(number: 9, url: "https://github.com/acme/app/pull/9")
        var thread = makeThread()
        thread.pullRequests = [pullRequest(1, state: "open", source: "stack-dismissed")]
        thread.branchPullRequest = pullRequest(9, state: nil)

        XCTAssertEqual(thread.info(environmentId: "env-mini").pullRequest, expectedPullRequest)
    }

    func testBranchsPullRequestStaysHiddenOnceTheUserDismissedIt() {
        var thread = makeThread()
        thread.pullRequests = [pullRequest(9, state: "open", source: "stack-dismissed")]
        thread.branchPullRequest = pullRequest(9, state: nil)

        XCTAssertNil(thread.info(environmentId: "env-mini").pullRequest)
    }

    func testPullRequestLinkThatIsNoWebAddressIsLeftOut() {
        for url in ["file:///Applications/Calculator.app", "ssh://acme/app/pull/1", "acme/app/pull/1"] {
            var thread = makeThread()
            thread.branchPullRequest = .init(number: 1, url: url)

            XCTAssertNil(thread.info(environmentId: "env-mini").pullRequest, url)
        }
    }

    // MARK: - Conversation

    func testNewPromptStartsTheExchangeOver() {
        var conversation = makeConversation([item("user_message", 1, "Fix it"), item("assistant_message", 2, "Fixed.")])

        conversation.apply(item("user_message", 3, "Now rename it"))

        XCTAssertEqual(conversation.prompt?.text, "Now rename it")
        XCTAssertEqual(conversation.replies, [])
    }

    func testReplyThatArrivesLateTakesItsPlace() {
        let expectedReplies = ["First.", "Second."]

        let conversation = makeConversation([
            item("user_message", 1, "Fix it"), item("assistant_message", 3, "Second."), item("assistant_message", 2, "First."),
        ])

        XCTAssertEqual(conversation.replies.map(\.text), expectedReplies)
    }

    func testReplyIsLeftOutUntilItIsWhole() {
        var half = item("assistant_message", 2, "Fix")
        half.streaming = true
        var conversation = makeConversation([item("user_message", 1, "Fix it"), half])
        XCTAssertEqual(conversation.replies, [], "precondition: the half-written reply is not shown")

        conversation.apply(item("assistant_message", 2, "Fixed."))

        XCTAssertEqual(conversation.replies.map(\.text), ["Fixed."])
    }

    func testMessagesAForkBroughtFromItsSourceAreLeftOut() {
        let conversation = makeConversation([
            item("user_message", 9, "Old question", thread: "source"), item("user_message", 1, "New question"),
        ])

        XCTAssertEqual(conversation.prompt?.text, "New question")
    }

    func testRolledBackExchangeGivesWayToTheOneBeforeIt() {
        let expectedReplies = ["First answer."]
        let first = [item("user_message", 1, "First question"), item("assistant_message", 2, "First answer.")]
        var conversation = makeConversation(first + [item("user_message", 3, "Second question"), item("assistant_message", 4, "Second answer.")])

        conversation.catchUp(on: first)

        XCTAssertEqual(conversation.prompt?.text, "First question")
        XCTAssertEqual(conversation.replies.map(\.text), expectedReplies)
    }

    func testAnsweredRequestIsNoLongerOpen() {
        var request = item("approval_request", 2, nil, status: "waiting")
        request.prompt = "rm -rf build"
        var conversation = makeConversation([request])
        XCTAssertEqual(conversation.openRequests, [request], "precondition: the request is open")

        request.status = "completed"
        conversation.apply(request)

        XCTAssertEqual(conversation.openRequests, [])
    }

    // MARK: - Helpers

    private func makeThread(status: String = "running", agent: String = "claudeAgent") -> T3RemoteThread {
        T3RemoteThread(id: "a", title: "Fix the login redirect", providerInstanceId: agent, status: status)
    }

    private func pullRequest(_ number: Int, state: String?, source: String? = nil) -> T3RemoteThread.PullRequest {
        .init(
            number: number,
            url: "https://github.com/acme/app/pull/\(number)",
            source: source,
            snapshot: state.map { .init(state: $0) }
        )
    }

    private func item(_ type: String, _ ordinal: Int, _ text: String?, status: String = "completed", thread: String = "a") -> T3RemoteItem {
        T3RemoteItem(id: "\(thread)-\(ordinal)", threadId: thread, type: type, ordinal: ordinal, status: status, text: text)
    }

    private func makeConversation(_ items: [T3RemoteItem]) -> T3RemoteConversation {
        var conversation = T3RemoteConversation(threadId: "a")
        items.forEach { conversation.apply($0) }
        return conversation
    }
}
