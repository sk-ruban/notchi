import os
import XCTest
@testable import notchi

@MainActor
final class T3RemoteServiceTests: XCTestCase {
    private static let environmentId = "env-mini"
    private static let localEnvironmentId = "env-macbook"
    private static let title = "Fix the login redirect"
    private static let approval = T3RemoteThread.PendingRequest(kind: "command")
    // After those for the thread list and the agents.
    private static let firstTimelineRequest = "3"
    private static let patience: Duration = .seconds(10)
    // Longer than any test, so a slow machine can't make a healthy connection look silent.
    private static let restingHeartbeat: Duration = .seconds(60)

    private var deliveredEvents: [NormalizedAgentEvent] = []
    private var savedPairings: [T3RemotePairing?] = []
    private var keychainAcceptsChanges = true
    /// Why the saved pairing can't be read, if it can't.
    private var pairingReadError: KeychainReadError?
    private var notedClaudeAccounts = 0

    override func setUp() async throws {
        try await super.setUp()
        SessionStore.shared.setClaudeAccountObserverForTesting { [weak self] _, _ in self?.notedClaudeAccounts += 1 }
        // Keep the real last-used mascot preference out of tests.
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
        deliveredEvents = []
        savedPairings = []
        keychainAcceptsChanges = true
        notedClaudeAccounts = 0
    }

    override func tearDown() async throws {
        Array(SessionStore.shared.sessions.keys).forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        try await super.tearDown()
    }

    // MARK: - Threads

    func testWorkingThreadIsShownWorkingUnderItsTitle() {
        let service = makeService()

        service.apply([.list([makeThread("a", "running")])])

        XCTAssertEqual(shownSession("a")?.task, .working)
        XCTAssertEqual(shownSession("a").map(SessionStore.shared.displaySessionLabel), Self.title)
    }

    func testRenamedThreadChangesItsLabel() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        service.apply([.thread(makeThread("a", "running", title: "Fix sign-in"))])

        XCTAssertEqual(shownSession("a").map(SessionStore.shared.displaySessionLabel), "Fix sign-in")
    }

    func testRowOfAThreadStillNamedAfterItsPromptSaysItOnce() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        service.apply([.timeline(threadId: "a", items: [item("user_message", 1, Self.title + "\nIt loops on Safari.")])])

        XCTAssertEqual(shownSession("a").map(SessionStore.shared.displayTitle), Self.title)
    }

    func testRowOfAThreadShowsItsTitleAndItsPrompt() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        service.apply([.timeline(threadId: "a", items: [item("user_message", 1, "It loops on Safari.")])])

        XCTAssertEqual(shownSession("a").map(SessionStore.shared.displayTitle), "Fix the login redirect - It loops on Safari.")
    }

    func testThreadShowsItsBranchPullRequestAndHowLongItHasWorked() {
        let expectedStart = Date(timeIntervalSince1970: 1_798_583_079)
        let expectedPullRequest = GitPullRequest(number: 7, url: "https://github.com/acme/app/pull/7")
        var thread = makeThread("a", "running")
        thread.branch = "fix/login"
        thread.branchPullRequest = .init(number: 7, url: "https://github.com/acme/app/pull/7")
        thread.activityRunStartedAt = "2026-12-29T22:24:39.000Z"
        let service = makeService()

        service.apply([.list([thread])])

        XCTAssertEqual(shownSession("a")?.gitBranch, "fix/login")
        XCTAssertEqual(shownSession("a")?.gitPullRequest, expectedPullRequest)
        XCTAssertEqual(shownSession("a")?.workingSince, expectedStart)
    }

    func testFinishedThreadGoesIdleWithAStopEvent() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        service.apply([.thread(makeThread("a", "completed"))])

        XCTAssertEqual(shownSession("a")?.task, .idle)
        XCTAssertEqual(deliveredEvents, [.userPromptSubmitted, .stop])
    }

    func testThreadTheUserStoppedGoesIdleWithoutAStopEvent() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        service.apply([.thread(makeThread("a", "interrupted"))])

        XCTAssertEqual(shownSession("a")?.task, .idle)
        XCTAssertEqual(deliveredEvents, [.userPromptSubmitted])
    }

    func testThreadThatLeavesTheListIsRemoved() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        service.apply([.threadRemoved(id: "a")])

        XCTAssertNil(shownSession("a"))
    }

    func testEndOfAThreadTheUserDismissedDeliversNoEvent() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        SessionStore.shared.dismissSession(sessionKey("a"))

        service.apply([.threadRemoved(id: "a")])

        XCTAssertEqual(deliveredEvents, [.userPromptSubmitted])
    }

    func testRemoteClaudeThreadSaysNothingAboutThisMacsClaudeAccounts() {
        let service = makeService()

        service.apply([.list([makeThread("a", "running")])])

        XCTAssertEqual(notedClaudeAccounts, 0)
    }

    func testThreadStillWaitingForTheUserIsWokenUp() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])
        shownSession("a")?.updateTask(.sleeping)

        service.apply([.thread(makeThread("a", "running", asks: true))])

        XCTAssertEqual(shownSession("a")?.task, .waiting)
    }

    func testBusyThreadComesBackWhenItsSessionWasPutAwayWhileDisconnected() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeThread("b", "completed")])])
        // What notchi does to sessions that slept through the night, as after closing the lid.
        SessionStore.shared.dismissSession(sessionKey("a"))

        service.apply([.list([makeThread("a", "running"), makeThread("b", "completed")])])

        XCTAssertEqual(shownSession("a")?.task, .working)
        XCTAssertNil(shownSession("b"))
    }

    func testDismissedThreadComesBackWhenItFinishes() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        SessionStore.shared.dismissSession(sessionKey("a"))

        service.apply([.thread(makeThread("a", "completed"))])

        XCTAssertEqual(shownSession("a")?.task, .idle)
    }

    func testDismissedThreadComesBackWithItsNextRun() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        SessionStore.shared.dismissSession(sessionKey("a"))
        service.apply([.thread(makeThread("a", "running"))])
        XCTAssertNil(shownSession("a"), "precondition: the same run leaves it dismissed")

        service.apply([.thread(makeThread("a", "running", run: "run-2"))])

        XCTAssertEqual(shownSession("a")?.task, .working)
    }

    func testSubagentThatFinishesLeavesTheRunningOnes() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a"), makeSubagent("c", of: "a")])])

        service.apply([.thread(makeSubagent("b", of: "a", status: "completed"))])

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.id), ["c"])
    }

    func testSubagentThatNeedsAnApprovalIsShownWaiting() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a")])])

        service.apply([.thread(makeSubagent("b", of: "a", request: Self.approval))])

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.task), [.waiting])
    }

    func testApprovedSubagentIsShownWorkingAgain() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a", request: Self.approval)])])

        service.apply([.thread(makeSubagent("b", of: "a"))])

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.task), [.working])
    }

    func testBusySubagentIsShownBesideItsThreadUnderItsTitle() {
        let service = makeService()

        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a", title: "Check the cookies")])])

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.title), ["Check the cookies"])
        XCTAssertNil(shownSession("b"))
    }

    // MARK: - Conversations

    func testSubagentCodexNamedByPathIsShownUnderItsName() {
        let service = makeService()

        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a", title: "/root/count_txt")])])

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.label), ["Count txt"])
    }

    func testThreadShowsItsNewestPromptAndTheRepliesToIt() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        service.apply([.timeline(threadId: "a", items: [
            item("user_message", 1, "Old question"), item("assistant_message", 2, "Old answer"),
            item("user_message", 3, "Fix the redirect"), item("assistant_message", 4, "On it."),
        ])])
        service.apply([.item(item("assistant_message", 5, "Fixed."))])

        XCTAssertEqual(shownSession("a")?.lastUserPrompt, "Fix the redirect")
        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), ["On it.", "Fixed."])
    }

    func testPromptStaysWhenTheRecentTimelineOfALongTurnStartsAfterIt() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        service.apply([.timeline(threadId: "a", items: [item("user_message", 1, "Fix it"), item("assistant_message", 2, "On it.")])])

        service.apply([.timeline(threadId: "a", items: [item("assistant_message", 90, "Halfway.")])])

        XCTAssertEqual(shownSession("a")?.lastUserPrompt, "Fix it")
        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), ["On it.", "Halfway."])
    }

    func testQuestionAnsweredWhileTheConnectionWasLostIsNotShownWithTheNextOne() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])
        service.apply([.timeline(threadId: "a", items: [question("Which database?", 2)])])

        service.apply([.timeline(threadId: "a", items: [question("Which port?", 90)])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), ["Which port?"])
    }

    func testCorrectedReplyReplacesTheOneShown() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        service.apply([.timeline(threadId: "a", items: [item("user_message", 1, "Fix it"), item("assistant_message", 2, "Fixd.")])])

        service.apply([.item(item("assistant_message", 2, "Fixed."))])

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), ["Fixed."])
    }

    func testCorrectedReplyOfASubagentReplacesTheOneShown() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a")])])
        service.apply([.timeline(threadId: "b", items: [item("assistant_message", 2, "Two are stal.", thread: "b")])])

        service.apply([.item(item("assistant_message", 2, "Two are stale.", thread: "b"))])

        XCTAssertEqual(shownSession("a")?.feedSubagent(id: "b")?.replies.map(\.text), ["Two are stale."])
    }

    func testNewPromptTakesTheLastOnesFinishedSubagentsOutOfTheFeed() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a")])])
        service.apply([.timeline(threadId: "a", items: [item("user_message", 1, "Fix it")])])
        service.apply([.thread(makeSubagent("b", of: "a", status: "completed"))])
        XCTAssertEqual(shownSession("a")?.feedSubagents.map(\.id), ["b"], "precondition: the finished subagent is in the feed")

        service.apply([.item(item("user_message", 3, "Now rename it"))])

        XCTAssertEqual(shownSession("a")?.feedSubagents.map(\.id), [])
    }

    func testRepliesStayWhenTheThreadGoesBackToWork() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        service.apply([.timeline(threadId: "a", items: [item("user_message", 1, "Fix it"), item("assistant_message", 2, "Fixed.")])])
        service.apply([.thread(makeThread("a", "completed"))])

        service.apply([.thread(makeThread("a", "running"))])

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), ["Fixed."])
    }

    func testFailedThreadShowsWhyItFailed() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        service.apply([.timeline(threadId: "a", items: [item("user_message", 1, "Fix it"), item("assistant_message", 2, "Trying.")])])
        var failed = makeThread("a", "failed")
        failed.lastError = "You've hit your usage limit."

        service.apply([.thread(failed)])

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), ["Trying.", "You've hit your usage limit."])
    }

    func testSubagentShowsItsOwnConversation() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a", title: "Check the cookies")])])

        service.apply([.timeline(threadId: "b", items: [
            item("user_message", 1, "Look at the cookies", thread: "b"), item("assistant_message", 2, "Two are stale.", thread: "b"),
        ])])

        XCTAssertEqual(shownSession("a")?.feedSubagent(id: "b")?.prompt, "Look at the cookies")
        XCTAssertEqual(shownSession("a")?.feedSubagent(id: "b")?.replies.map(\.text), ["Two are stale."])
    }

    // MARK: - Requests

    func testThreadThatAsksShowsItsQuestionAndWaits() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        service.apply([.timeline(threadId: "a", items: [question("Which database?", 2)])])

        service.apply([.thread(makeThread("a", "running", asks: true))])

        XCTAssertEqual(shownSession("a")?.task, .waiting)
        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), ["Which database?"])
    }

    func testQuestionThatArrivesAfterTheThreadStartedWaitingIsShown() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])

        service.apply([.timeline(threadId: "a", items: [question("Which database?", 2)])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), ["Which database?"])
    }

    func testSubagentsApprovalIsShownOnItsThread() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a", request: Self.approval)])])

        service.apply([.timeline(threadId: "b", items: [approval("rm cookies.db", 2, thread: "b")])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), ["rm cookies.db"])
    }

    func testSubagentsApprovalIsShownWhenItBringsADismissedThreadBack() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running"), makeSubagent("b", of: "a")])])
        service.apply([.timeline(threadId: "b", items: [approval("rm cookies.db", 2, thread: "b")])])
        SessionStore.shared.dismissSession(sessionKey("a"))

        service.apply([.thread(makeSubagent("b", of: "a", request: Self.approval))])
        service.apply([.timeline(threadId: "b", items: [approval("rm cookies.db", 2, thread: "b")])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), ["rm cookies.db"])
    }

    func testCardLeavesOutAQuestionASubagentAskedItsThread() {
        let service = makeService()
        service.apply([.list([
            makeThread("a", "running", asks: true),
            makeSubagent("b", of: "a", request: .init(kind: "user_input", createdAt: "2026-12-29T22:33:35.305Z")),
        ])])

        service.apply([
            .timeline(threadId: "a", items: [question("Which database?", 2)]),
            .timeline(threadId: "b", items: [question("Which folder?", 2, thread: "b")]),
        ])

        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), ["Which database?"])
    }

    func testPasswordAnAgentAsksForIsNamedOnTheCard() {
        let expectedCard = [PendingQuestion(question: "To publish the package", header: "npm token", options: [])]
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])

        service.apply([.timeline(threadId: "a", items: [T3RemoteItem(
            id: "a-2", threadId: "a", type: "secret_request", ordinal: 2, status: "waiting",
            reason: "To publish the package", label: "npm token"
        )])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions, expectedCard)
    }

    func testLinkToAnotherMachineAnAgentAsksForIsExplainedOnTheCard() {
        let expectedCard = [PendingQuestion(question: "To run the tests there", header: "Waiting for you", options: [])]
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])

        service.apply([.timeline(threadId: "a", items: [T3RemoteItem(
            id: "a-2", threadId: "a", type: "link_request", ordinal: 2, status: "waiting", reason: "To run the tests there"
        )])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions, expectedCard)
    }

    func testWorkOnlyTheUserCanFinishIsNamedOnTheCard() {
        let expectedCard = [PendingQuestion(question: "Wait for the GitHub sign-in", header: "Waiting for you", options: [])]
        var thread = makeThread("a", "completed")
        thread.pendingBackgroundTasks = [.init(kind: "command", description: "Wait for the GitHub sign-in", needsUserAction: true)]
        let service = makeService()

        service.apply([.list([thread])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions, expectedCard)
    }

    func testWorkOnlyTheUserCanFinishStillGetsACardWithoutADescription() {
        let expectedCard = [PendingQuestion(question: "Waiting for you", header: nil, options: [])]
        var thread = makeThread("a", "completed")
        thread.pendingBackgroundTasks = [.init(kind: "command", needsUserAction: true)]
        let service = makeService()

        service.apply([.list([thread])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions, expectedCard)
    }

    func testQuestionWithTheSameWordingShowsItsNewChoices() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])
        service.apply([.timeline(threadId: "a", items: [question("Which database?", 2, choices: ["SQLite"])])])

        service.apply([.timeline(threadId: "a", items: [question("Which database?", 4, choices: ["Postgres"])])])

        XCTAssertEqual(shownSession("a")?.pendingQuestions.first?.options.map(\.label), ["Postgres"])
    }

    func testAnsweredThreadGoesOnWorkingWithoutItsQuestion() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])
        service.apply([.timeline(threadId: "a", items: [question("Which database?", 2)])])

        service.apply([.thread(makeThread("a", "running"))])

        XCTAssertEqual(shownSession("a")?.task, .working)
        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), [])
    }

    func testQuestionStaysWhenTheUserTriesToDismissItHere() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running", asks: true)])])
        service.apply([.timeline(threadId: "a", items: [question("Which database?", 2)])])

        SessionStore.shared.cancelPendingQuestion(in: sessionKey("a"))

        XCTAssertEqual(shownSession("a")?.pendingQuestions.map(\.question), ["Which database?"])
    }

    // MARK: - Pairing

    func testPairingSavesTheSignInAndTheMachineItIsWith() async throws {
        let service = makeService(server: Server())
        addTeardownBlock { await service.stop() }

        try await service.pair(address: "100.80.1.2", code: " ABCD2345EFGH ")

        let saved = try XCTUnwrap(savedPairings.last ?? nil)
        XCTAssertEqual(saved.address.absoluteString, "http://100.80.1.2:3773/")
        XCTAssertEqual(saved.environmentId, Self.environmentId)
        XCTAssertEqual(saved.token, "token-1")
        XCTAssertEqual(service.machineName, "Mac mini")
    }

    func testPairingAcceptsTheWholeLineTheCommandPrints() async throws {
        let service = makeService(server: Server())
        addTeardownBlock { await service.stop() }

        try await service.pair(address: "100.80.1.2", code: "Token: ABCD2345EFGH")

        XCTAssertEqual(service.machineName, "Mac mini")
    }

    func testPairingWithThisMacIsRefusedWithoutSpendingTheCode() async {
        let server = Server(environmentId: Self.localEnvironmentId)

        await assertPairingFails(.thisMac, with: server)

        XCTAssertEqual(server.spentCodes, 0)
    }

    func testPairingWithAnUnknownProtocolIsRefusedWithoutSpendingTheCode() async {
        let server = Server(protocolVersion: 3)

        await assertPairingFails(.unsupportedVersion, with: server)

        XCTAssertEqual(server.spentCodes, 0)
    }

    func testPairingWithALockedKeychainIsRefusedWithoutSpendingTheCode() async {
        let server = Server()
        pairingReadError = .locked

        await assertPairingFails(.keychainLocked, with: server)

        XCTAssertEqual(server.spentCodes, 0)
    }

    func testPairingMacOSDoesNotLetNotchiReadIsReportedNotAllowed() {
        pairingReadError = .notAllowed

        let service = start(Server())

        XCTAssertEqual(service.status, .pairingUnreadable(.notAllowed))
    }

    func testPairingMacOSDoesNotLetNotchiReadOffersPairingAgain() {
        XCTAssertTrue(T3RemoteService.Status.pairingUnreadable(.notAllowed).needsPairing)
    }

    func testPairingInALockedKeychainDoesNotOfferPairingAgain() {
        XCTAssertFalse(T3RemoteService.Status.pairingUnreadable(.locked).needsPairing)
    }

    func testPairingInALockedKeychainIsReportedLocked() {
        pairingReadError = .locked

        let service = start(Server())

        XCTAssertEqual(service.status, .pairingUnreadable(.locked))
    }

    func testPairingInALockedKeychainConnectsOnceItIsUnlocked() async throws {
        let server = Server()
        pairingReadError = .locked
        let service = start(server)

        pairingReadError = nil

        let socket = try await connection(1, to: server)
        socket.deliver(listMessage([]))
        try await waitUntil { service.status == .connected }
    }

    func testUnpairingRemovesTheSessionsAndTheSavedSignIn() throws {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])

        try service.unpair()

        XCTAssertNil(shownSession("a"))
        XCTAssertEqual(savedPairings, [nil])
    }

    func testUnpairingKeepsTheSessionsWhenTheKeychainKeepsTheSignIn() {
        let service = makeService()
        service.apply([.list([makeThread("a", "running")])])
        keychainAcceptsChanges = false

        XCTAssertThrowsError(try service.unpair()) { XCTAssertEqual($0 as? T3RemoteError, .pairingNotRemoved) }

        XCTAssertEqual(shownSession("a")?.task, .working)
    }

    // MARK: - Connection

    func testConnectingShowsTheThreadsAndFollowsTheTimelinesOfTheShownOnes() async throws {
        let server = Server()
        let service = start(server)
        let socket = try await connection(1, to: server)

        socket.deliver(listMessage([("a", "running"), ("b", "completed")]))

        try await waitUntil { socket.followedThreads == ["a"] }
        XCTAssertEqual(service.status, .connected)
        XCTAssertEqual(shownSession("a")?.task, .working)
        XCTAssertNil(shownSession("b"))
    }

    func testEveryChunkIsAcknowledged() async throws {
        let server = Server()
        _ = start(server)
        let socket = try await connection(1, to: server)

        socket.deliver(listMessage([]))
        socket.deliver(#"{"_tag": "Pong"}"#)
        socket.deliver(listMessage([("a", "running")]))

        try await waitUntil { socket.sent(tag: "Ack").count == 2 }
        XCTAssertEqual(socket.sent(tag: "Ack").compactMap { $0["requestId"] as? String }, ["1", "1"])
    }

    func testTimelineOfADismissedSessionIsNoLongerFollowed() async throws {
        let server = Server()
        _ = start(server)
        let socket = try await connection(1, to: server)
        socket.deliver(listMessage([("a", "running")]))
        try await waitUntil { socket.followedThreads == ["a"] }

        SessionStore.shared.dismissSession(sessionKey("a"))
        socket.deliver(threadMessage("a", "running"))

        try await waitUntil { socket.sent(tag: "Interrupt").count == 1 }
        XCTAssertEqual(socket.sent(tag: "Interrupt").first?["requestId"] as? String, Self.firstTimelineRequest)
    }

    func testTimelineThatT3CodeStopsSendingIsFollowedAgain() async throws {
        let server = Server()
        _ = start(server, heartbeatInterval: .milliseconds(100))
        let socket = try await connection(1, to: server)
        socket.answersPings = true
        socket.deliver(listMessage([("a", "running")]))
        try await waitUntil { socket.followedThreads == ["a"] }

        socket.deliver(#"{"_tag": "Exit", "requestId": "\#(Self.firstTimelineRequest)", "exit": {"_tag": "Failure", "cause": []}}"#)

        try await waitUntil { socket.followedThreads == ["a", "a"] }
    }

    func testTimelineOfARolledBackThreadIsReadAgain() async throws {
        let server = Server()
        _ = start(server)
        let socket = try await connection(1, to: server)
        socket.deliver(listMessage([("a", "running")]))
        try await waitUntil { socket.followedThreads == ["a"] }

        socket.deliver("""
            {"_tag": "Chunk", "requestId": "\(Self.firstTimelineRequest)", "values": [{"kind": "event", "sequence": 9, "event":
             {"id": "e", "threadId": "a", "type": "run.updated", "payload": {"id": "run-2", "threadId": "a", "status": "rolled_back"}}}]}
            """)

        try await waitUntil { socket.followedThreads == ["a", "a"] }
        XCTAssertEqual(socket.sent(tag: "Interrupt").compactMap { $0["requestId"] as? String }, [Self.firstTimelineRequest])
    }

    func testThreadThatFinishedWhileTheConnectionWasLostGoesIdleOnceItIsBack() async throws {
        let server = Server()
        let service = start(server)
        let first = try await connection(1, to: server)
        first.deliver(listMessage([("a", "running")]))
        try await waitUntil { self.shownSession("a")?.task == .working }

        first.close()
        let second = try await connection(2, to: server)
        second.deliver(listMessage([("a", "completed")]))

        try await waitUntil { self.shownSession("a")?.task == .idle }
        XCTAssertEqual(service.status, .connected)
        XCTAssertEqual(deliveredEvents, [.userPromptSubmitted, .stop])
    }

    func testSilentConnectionIsReplaced() async throws {
        let server = Server()
        _ = start(server, heartbeatInterval: .milliseconds(50))
        _ = try await connection(1, to: server)

        // Nothing answers the pings on the first socket.
        let second = try await connection(2, to: server)

        try await waitUntil { !second.calls.isEmpty }
        XCTAssertEqual(second.calls.first, "orchestration.subscribeShell")
    }

    func testRevokedSignInRemovesTheSessionsAndStopsTrying() async throws {
        let server = Server()
        let service = start(server)
        let socket = try await connection(1, to: server)
        socket.deliver(listMessage([("a", "running")]))
        try await waitUntil { self.shownSession("a")?.task == .working }

        server.isSignInRevoked = true
        socket.close()

        try await waitUntil { service.status == .signInEnded }
        XCTAssertNil(shownSession("a"))
        let refusedRenewals = server.renewals
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.renewals, refusedRenewals)
    }

    func testSignInIsRenewedWhileTheConnectionLasts() async throws {
        let server = Server()
        _ = start(server, renewalInterval: .milliseconds(20))
        let socket = try await connection(1, to: server)
        socket.deliver(listMessage([]))

        // The first renewal opened the connection.
        try await waitUntil { server.renewals >= 3 }

        XCTAssertEqual(server.sockets.count, 1)
    }

    func testConnectionThatKeepsDroppingIsRetriedMoreSlowly() async throws {
        let server = Server()
        _ = start(server, retryDelays: [.milliseconds(10), .seconds(60)])
        for number in 1...2 {
            let socket = try await connection(number, to: server)
            socket.deliver(listMessage([]))
            socket.close()
        }

        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(server.sockets.count, 2)
    }

    func testUnreachableMacIsTriedAgain() async throws {
        let server = Server()
        server.isDown = true
        let service = start(server)
        try await waitUntil { service.status == .unreachable }

        server.isDown = false

        let socket = try await connection(1, to: server)
        socket.deliver(listMessage([]))
        try await waitUntil { service.status == .connected }
    }

    // MARK: - Usage

    func testConnectingAsksWhatTheAgentsSpentOverTheLastYear() async throws {
        let dayFormat = Date.ISO8601FormatStyle(timeZone: .autoupdatingCurrent).year().month().day()
        let expectedLastDay = Date().formatted(dayFormat)
        let expectedFirstDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -364, to: Date())).formatted(dayFormat)
        let server = Server(scope: "orchestration:read diagnostics:read")
        _ = start(server)

        let socket = try await connection(1, to: server)

        try await waitUntil { socket.calls.count == 3 }
        XCTAssertEqual(socket.calls, ["orchestration.subscribeShell", "subscribeServerConfig", "server.getUsageSummary"])
        let question = socket.sent(tag: "Request").last?["payload"] as? [String: Any]
        XCTAssertEqual(question?["sinceDay"] as? String, expectedFirstDay)
        XCTAssertEqual(question?["untilDay"] as? String, expectedLastDay)
        XCTAssertEqual(question?["timeZone"] as? String, TimeZone.autoupdatingCurrent.identifier)
    }

    func testPairingAgainAsksWhatTheAgentsSpentRightAway() async throws {
        let server = Server(scope: "orchestration:read diagnostics:read")
        let service = start(server)
        let first = try await connection(1, to: server)
        try await waitUntil { first.calls.contains("server.getUsageSummary") }

        try await service.pair(address: "100.80.1.2", code: "ABCD2345EFGH")

        let second = try await connection(2, to: server)
        second.deliver(listMessage([("a", "running")]))
        // The timeline is asked for after everything asked at the start.
        try await waitUntil { second.followedThreads == ["a"] }
        XCTAssertEqual(second.calls.filter { $0 == "server.getUsageSummary" }.count, 1)
    }

    func testWhatWasAskedOverALostConnectionIsAskedAgain() async throws {
        let expectedCalls = [
            "orchestration.subscribeShell", "subscribeServerConfig", "server.refreshProviders", "server.getUsageSummary",
        ]
        let server = Server(scope: "orchestration:read diagnostics:read")
        let service = start(server)
        let first = try await connection(1, to: server)
        service.isUsageShown = true
        try await waitUntil { Set(first.calls) == Set(expectedCalls) }

        // As after this Mac slept: the answers never come.
        first.close()

        let second = try await connection(2, to: server)
        try await waitUntil { second.calls.count >= expectedCalls.count }
        XCTAssertEqual(second.calls, expectedCalls)
    }

    func testSignInThatMayNotReadSpendDoesNotAskForIt() async throws {
        let server = Server(scope: "orchestration:read")
        _ = start(server)
        let socket = try await connection(1, to: server)

        socket.deliver(listMessage([("a", "running")]))

        // The timeline is asked for after everything asked at the start.
        try await waitUntil { socket.followedThreads == ["a"] }
        XCTAssertEqual(socket.calls, ["orchestration.subscribeShell", "subscribeServerConfig", "orchestration.subscribeThread"])
    }

    func testLimitsAreReadAgainWhenTheUsagePageOpensButNotEveryTime() async throws {
        let server = Server()
        let service = start(server)
        let socket = try await connection(1, to: server)
        try await waitUntil { socket.calls.count == 2 }

        for _ in 1...2 {
            service.isUsageShown = true
            try await waitUntil { socket.calls.contains("server.refreshProviders") }
            service.isUsageShown = false
        }

        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(socket.calls.filter { $0 == "server.refreshProviders" }.count, 1)
    }

    func testLimitsAreLeftAloneWhileTheUsagePageIsClosed() async throws {
        let server = Server()
        _ = start(server, heartbeatInterval: .milliseconds(20))

        // It would be done along with a ping. Unanswered ones only make notchi connect again.
        try await waitUntil { server.sockets.flatMap { $0.sent(tag: "Ping") }.count >= 3 }

        XCTAssertFalse(server.sockets.flatMap(\.calls).contains("server.refreshProviders"))
    }

    func testAgentsAndTheirSpendReachTheUsagePage() async throws {
        let server = Server(scope: "orchestration:read diagnostics:read")
        let service = start(server)
        let socket = try await connection(1, to: server)

        socket.deliver("""
            {"_tag": "Chunk", "requestId": "2", "values": [{"version": 1, "type": "snapshot", "config": {"providers": [
              {"instanceId": "claudeAgent", "driver": "claudeAgent", "displayName": "Claude Work", "enabled": true,
               "continuation": {"groupKey": "claude:home:/Users/me/.claude"}}]}}]}
            """)
        socket.deliver("""
            {"_tag": "Exit", "requestId": "3", "exit": {"_tag": "Success", "value": {"buckets": [], "sources": [
              {"fingerprint": {"provider": "codex", "resolvedHomePath": "/Users/me/.codex/sessions"}, "status": "ok"}]}}}
            """)

        try await waitUntil { service.usage.isCodexCounted }
        XCTAssertEqual(service.usage.claudeAccounts.map(\.name), ["Claude Work"])
    }

    func testUnpairingForgetsTheUsage() async throws {
        let service = makeService()
        await service.usage.update([T3RemoteAgent(instanceId: "claudeAgent", driver: "claudeAgent", enabled: true)])

        try service.unpair()

        XCTAssertEqual(service.usage.claudeAccounts, [])
    }

    // MARK: - Helpers

    /// Without a server, updates are applied by hand.
    private func makeService(
        server: Server? = nil,
        pairing: T3RemotePairing? = nil,
        retryDelays: [Duration] = [.milliseconds(10)],
        heartbeatInterval: Duration = restingHeartbeat,
        renewalInterval: Duration = T3RemoteService.defaultRenewalInterval
    ) -> T3RemoteService {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("T3RemoteServiceTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return T3RemoteService(
            api: server?.api ?? T3RemoteAPI(fetch: { _ in throw T3RemoteError.connectionLost }),
            readPairing: { [weak self] () throws(KeychainReadError) in
                if let error = self?.pairingReadError { throw error }
                return pairing
            },
            savePairing: { [weak self] pairing in
                self?.savedPairings.append(pairing)
                return self?.keychainAcceptsChanges ?? false
            },
            isKeychainLocked: { [weak self] in self?.pairingReadError == .locked },
            localEnvironmentId: { Self.localEnvironmentId },
            usage: T3RemoteUsage(
                spendStore: T3RemoteSpendStore(url: folder.appendingPathComponent("spend.json")),
                readSignIns: { [:] },
                refreshLocalCosts: {}
            ),
            handleEvent: { [weak self] event in
                self?.deliveredEvents.append(event.event)
                _ = SessionStore.shared.process(event)
            },
            retryDelays: retryDelays,
            heartbeatInterval: heartbeatInterval,
            renewalInterval: renewalInterval,
            lockedRetryInterval: .milliseconds(10)
        )
    }

    private func start(
        _ server: Server,
        retryDelays: [Duration] = [.milliseconds(10)],
        heartbeatInterval: Duration = restingHeartbeat,
        renewalInterval: Duration = T3RemoteService.defaultRenewalInterval
    ) -> T3RemoteService {
        let pairing = T3RemotePairing(
            address: URL(fileURLWithPath: "/"),
            environmentId: Self.environmentId,
            machineName: "Mac mini",
            deviceKey: T3DeviceKey().rawRepresentation,
            token: "token-1"
        )
        let service = makeService(
            server: server,
            pairing: pairing,
            retryDelays: retryDelays,
            heartbeatInterval: heartbeatInterval,
            renewalInterval: renewalInterval
        )
        addTeardownBlock { await service.stop() }
        service.start()
        return service
    }

    private func assertPairingFails(_ expectedError: T3RemoteError, with server: Server) async {
        do {
            try await makeService(server: server).pair(address: "100.80.1.2", code: "ABCD2345EFGH")
            XCTFail("Should have thrown \(expectedError)")
        } catch {
            XCTAssertEqual(error as? T3RemoteError, expectedError)
        }
    }

    private func waitUntil(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + Self.patience
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Waits for notchi to open its nth connection.
    private func connection(_ number: Int, to server: Server, file: StaticString = #filePath, line: UInt = #line) async throws -> Socket {
        try await waitUntil({ server.sockets.count >= number }, file: file, line: line)
        return try XCTUnwrap(server.sockets.dropFirst(number - 1).first, file: file, line: line)
    }

    private func sessionKey(_ id: String) -> ProviderSessionKey {
        ProviderSessionKey(provider: .claude, rawSessionId: id)
    }

    private func shownSession(_ id: String) -> SessionData? {
        SessionStore.shared.session(for: sessionKey(id))
    }

    private func makeThread(
        _ id: String,
        _ status: String,
        title: String = title,
        asks: Bool = false,
        run: String = "run-1"
    ) -> T3RemoteThread {
        T3RemoteThread(
            id: id,
            title: title,
            providerInstanceId: "claudeAgent",
            status: status,
            activeRunId: run,
            pendingRuntimeRequest: asks ? .init(kind: "user_input") : nil
        )
    }

    private func makeSubagent(
        _ id: String,
        of parentId: String,
        status: String = "running",
        title: String = "Subagent",
        request: T3RemoteThread.PendingRequest? = nil
    ) -> T3RemoteThread {
        var thread = makeThread(id, status, title: title)
        thread.pendingRuntimeRequest = request
        thread.lineage = .init(parentThreadId: parentId, relationshipToParent: "subagent")
        return thread
    }

    private func item(_ type: String, _ ordinal: Int, _ text: String, thread: String = "a") -> T3RemoteItem {
        T3RemoteItem(id: "\(thread)-\(ordinal)", threadId: thread, type: type, ordinal: ordinal, status: "completed", text: text)
    }

    private func approval(_ command: String, _ ordinal: Int, thread: String = "a") -> T3RemoteItem {
        T3RemoteItem(
            id: "\(thread)-\(ordinal)", threadId: thread, type: "approval_request", ordinal: ordinal, status: "waiting", prompt: command
        )
    }

    private func question(_ text: String, _ ordinal: Int, choices: [String] = [], thread: String = "a") -> T3RemoteItem {
        T3RemoteItem(
            id: "\(thread)-\(ordinal)",
            threadId: thread,
            type: "user_input_request",
            ordinal: ordinal,
            status: "waiting",
            questions: [.init(question: text, options: choices.map { .init(label: $0) })]
        )
    }

    private func listMessage(_ threads: [(id: String, status: String)]) -> String {
        let rows = threads.map { threadRow($0.id, $0.status) }.joined(separator: ",")
        return #"{"_tag": "Chunk", "requestId": "1", "values": [{"kind": "snapshot", "snapshot": {"threads": [\#(rows)]}}]}"#
    }

    private func threadMessage(_ id: String, _ status: String) -> String {
        #"{"_tag": "Chunk", "requestId": "1", "values": [{"kind": "thread.updated", "location": "active", "thread": \#(threadRow(id, status))}]}"#
    }

    private func threadRow(_ id: String, _ status: String) -> String {
        #"{"id": "\#(id)", "title": "\#(Self.title)", "providerInstanceId": "claudeAgent", "status": "\#(status)"}"#
    }
}

/// Stands in for T3 Code on the other Mac.
private nonisolated final class Server: Sendable {
    private struct State {
        var isSignInRevoked = false
        var isDown = false
        var spentCodes = 0
        var renewals = 0
        var sockets: [Socket] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let environment: String
    private let scope: String

    init(environmentId: String = "env-mini", protocolVersion: Int = 2, scope: String = "orchestration:read") {
        self.scope = scope
        environment = """
            {"environmentId": "\(environmentId)", "label": "Mac mini", "orchestrationProtocolVersion": \(protocolVersion),
             "capabilities": {"accessTokenRenewal": true}}
            """
    }

    var isSignInRevoked: Bool {
        get { state.withLock { $0.isSignInRevoked } }
        set { state.withLock { $0.isSignInRevoked = newValue } }
    }

    var isDown: Bool {
        get { state.withLock { $0.isDown } }
        set { state.withLock { $0.isDown = newValue } }
    }

    var spentCodes: Int { state.withLock { $0.spentCodes } }
    var renewals: Int { state.withLock { $0.renewals } }
    /// The connections notchi opened, in order.
    var sockets: [Socket] { state.withLock { $0.sockets } }

    var api: T3RemoteAPI {
        T3RemoteAPI(
            fetch: { request in
                guard !self.isDown, let url = request.url else { throw T3RemoteError.connectionLost }
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                let isRenewal = body.contains("subject_token=token-1")
                let isRefused = isRenewal ? self.isSignInRevoked : url.path.contains("oauth") && !body.contains("subject_token=ABCD2345EFGH")
                if url.path.contains("oauth") {
                    self.state.withLock { state in
                        if isRenewal { state.renewals += 1 } else { state.spentCodes += 1 }
                    }
                }
                let answer = switch url.lastPathComponent {
                case "environment": self.environment
                case "rpc": #"{"ticket": "ticket-1"}"#
                default: #"{"access_token": "\#(isRenewal ? "token-2" : "token-1")", "expires_in": 3600, "scope": "\#(self.scope)"}"#
                }
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: isRefused ? 401 : 200,
                    httpVersion: nil,
                    headerFields: nil
                )
                return (Data(answer.utf8), try XCTUnwrap(response))
            },
            openSocket: { _ in
                let socket = Socket()
                self.state.withLock { $0.sockets.append(socket) }
                return socket
            }
        )
    }
}

private nonisolated final class Socket: T3RemoteSocket {
    private let messages: AsyncStream<String>
    private let newMessage: AsyncStream<String>.Continuation
    private let sentMessages = OSAllocatedUnfairLock<[String]>(initialState: [])
    private let pingAnswers = OSAllocatedUnfairLock(initialState: false)

    var answersPings: Bool {
        get { pingAnswers.withLock { $0 } }
        set { pingAnswers.withLock { $0 = newValue } }
    }

    init() {
        (messages, newMessage) = AsyncStream.makeStream()
    }

    func deliver(_ message: String) {
        newMessage.yield(message)
    }

    func send(_ text: String) async throws {
        sentMessages.withLock { $0.append(text) }
        if answersPings, text.contains("Ping") {
            deliver(#"{"_tag": "Pong"}"#)
        }
    }

    func receive() async throws -> String {
        for await message in messages { return message }
        throw T3RemoteError.connectionLost
    }

    func close() {
        newMessage.finish()
    }

    func sent(tag: String) -> [[String: Any]] {
        sentMessages.withLock { $0 }
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .filter { $0["_tag"] as? String == tag }
    }

    /// What notchi asked for, in order.
    var calls: [String] {
        sent(tag: "Request").compactMap { $0["tag"] as? String }
    }

    var followedThreads: [String] {
        sent(tag: "Request").compactMap { ($0["payload"] as? [String: Any])?["threadId"] as? String }
    }
}
