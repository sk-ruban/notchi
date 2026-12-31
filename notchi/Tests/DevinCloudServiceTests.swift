import os
import XCTest
@testable import notchi

@MainActor
final class DevinCloudServiceTests: XCTestCase {
    private var deliveredEvents: [NormalizedAgentEvent] = []
    private var savedTokens: [String?] = []
    private var keychainAcceptsChanges = true
    /// Why the saved token can't be read, if it can't.
    private var tokenReadError: KeychainReadError?
    private var spendChangeCount = 0
    private var spendStore = DevinCloudSpendStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("unused.json"))

    override func setUp() async throws {
        try await super.setUp()
        // Keep session tests away from the real Claude config folders.
        SessionStore.shared.setClaudeAccountObserverForTesting { _, _ in }
        // Keep the real last-used mascot preference out of tests.
        SessionStore.shared.setLastUsedProviderRecorderForTesting { _ in }
        deliveredEvents = []
        savedTokens = []
        keychainAcceptsChanges = true
        spendChangeCount = 0
        // Keep the real spend history, and the real cost store, out of tests.
        let spendURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DevinCloudServiceSpend-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: spendURL) }
        spendStore = DevinCloudSpendStore(url: spendURL)
    }

    override func tearDown() async throws {
        let sessionKeys = Array(SessionStore.shared.sessions.keys)
        sessionKeys.forEach { SessionStore.shared.dismissSession($0) }
        SessionStore.shared.resetTestingHooks()
        try await super.tearDown()
    }

    func testWorkingCloudSessionIsShownWorking() {
        let service = makeService()

        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        XCTAssertEqual(shownSession("a")?.task, .working)
    }

    func testCloudSessionIsLabelledWithItsTitle() {
        let expectedLabel = "Fix misaligned icon"
        let service = makeService()

        service.apply([makeSession("a", detail: "working", title: "Fix misaligned icon")], isFirstPoll: true)

        XCTAssertEqual(shownSession("a").map(SessionStore.shared.displaySessionLabel), expectedLabel)
    }

    func testUntitledCloudSessionIsLabelledDevinCloud() {
        let expectedLabel = "Devin Cloud #1"
        let service = makeService()

        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        XCTAssertEqual(shownSession("a").map(SessionStore.shared.displaySessionLabel), expectedLabel)
    }

    func testCloudSessionsSharingATitleAreNumbered() {
        let expectedLabels: Set<String> = ["Sync docs #1", "Sync docs #2"]
        let service = makeService()

        service.apply(
            [makeSession("a", detail: "working", title: "Sync docs"), makeSession("b", detail: "working", title: "Sync docs")],
            isFirstPoll: true
        )

        let labels = Set(["a", "b"].compactMap { shownSession($0).map(SessionStore.shared.displaySessionLabel) })
        XCTAssertEqual(labels, expectedLabels)
    }

    func testCloudSessionShowsThePullRequestDevinReports() {
        let expectedPullRequest = GitPullRequest(number: 128, url: "https://github.com/acme/app/pull/128")
        let service = makeService()
        var session = makeSession("a", detail: "working")
        session.pullRequests = [.init(url: "https://github.com/acme/app/pull/128", state: "open")]

        service.apply([session], isFirstPoll: true)

        XCTAssertEqual(shownSession("a")?.gitPullRequest, expectedPullRequest)
    }

    func testTitleGivenAfterTheSessionAppearedReplacesItsLabel() {
        let expectedLabel = "Fix misaligned icon"
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        service.apply([makeSession("a", detail: "working", title: "Fix misaligned icon")], isFirstPoll: false)

        XCTAssertEqual(shownSession("a").map(SessionStore.shared.displaySessionLabel), expectedLabel)
    }

    func testCloudSessionWaitingOnTheUserIsShownIdle() {
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        service.apply([makeSession("a", detail: "waiting_for_user")], isFirstPoll: false)

        XCTAssertEqual(shownSession("a")?.task, .idle)
    }

    func testSuspendedCloudSessionIsRemoved() {
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        service.apply([makeSession("a", status: "suspended", detail: "inactivity")], isFirstPoll: false)

        XCTAssertNil(shownSession("a"))
    }

    func testEndOfACloudSessionTheUserDismissedDeliversNoEvent() {
        let expectedEvents: [NormalizedAgentEvent] = [.userPromptSubmitted]
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        SessionStore.shared.dismissSession(sessionKey("a"))

        service.apply([], isFirstPoll: false)

        XCTAssertEqual(deliveredEvents, expectedEvents)
    }

    func testWorkingChildIsShownAsASubagentTitledAfterTheChildSession() {
        let expectedSubagentTitles = ["Judge P1 on release"]
        let service = makeService()

        service.apply(
            [
                makeSession("a", detail: "working"),
                makeSession("child", detail: "working", title: "Judge P1 on release", parent: "a"),
            ],
            isFirstPoll: true
        )

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.title), expectedSubagentTitles)
    }

    func testChildSessionGetsNoSpriteOfItsOwn() {
        let service = makeService()

        service.apply(
            [makeSession("a", detail: "working"), makeSession("child", detail: "working", parent: "a")],
            isFirstPoll: true
        )

        XCTAssertNil(shownSession("child"))
    }

    func testChildThatStopsWorkingLeavesItsParentsRunningSubagents() {
        let service = makeService()
        let parent = makeSession("a", detail: "working")
        service.apply([parent, makeSession("child", detail: "working", parent: "a")], isFirstPoll: true)

        service.apply([parent, makeSession("child", status: "suspended", detail: "inactivity", parent: "a")], isFirstPoll: false)

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.id), [])
    }

    func testSessionTheLocalHooksFollowIsNotTakenOverByTheCloud() {
        let localEvent = HookEvent(
            provider: .devin,
            rawSessionId: "a",
            transcriptPath: nil,
            cwd: "/tmp/project",
            event: .userPromptSubmitted,
            status: "processing"
        )
        _ = SessionStore.shared.process(localEvent)
        let service = makeService()

        service.apply([makeSession("a", detail: "waiting_for_user")], isFirstPoll: false)

        XCTAssertEqual(deliveredEvents, [])
    }

    func testDisconnectRemovesTheCloudSessions() throws {
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        try service.disconnect()

        XCTAssertNil(shownSession("a"))
    }

    func testDisconnectDeletesTheSavedToken() throws {
        let expectedSavedTokens: [String?] = [nil]
        let service = makeService()

        try service.disconnect()

        XCTAssertEqual(savedTokens, expectedSavedTokens)
    }

    func testConnectSavesTheTokenWithoutSurroundingWhitespace() async throws {
        let expectedSavedTokens: [String?] = ["cog_test"]
        let service = makeService(identityStatus: 200)
        addTeardownBlock { await service.stopPolling() }

        try await service.connect(token: "  cog_test\n")

        XCTAssertEqual(savedTokens, expectedSavedTokens)
    }

    func testConnectMarksTheServiceConnected() async throws {
        let service = makeService(identityStatus: 200)
        addTeardownBlock { await service.stopPolling() }

        try await service.connect(token: "cog_test")

        XCTAssertEqual(service.connection, .connected)
    }

    func testConnectWithATokenDevinRejectsSavesNothing() async {
        let expectedSavedTokens: [String?] = []
        let service = makeService(identityStatus: 401)

        try? await service.connect(token: "cog_bad")

        XCTAssertEqual(savedTokens, expectedSavedTokens)
    }

    func testConnectWithATokenReplacedWhileDevinCheckedItSavesNothing() async {
        let expectedSavedTokens: [String?] = []
        let service = makeService(identityStatus: 200)

        try? await service.connect(token: "cog_old", isStillWanted: { false })

        XCTAssertEqual(savedTokens, expectedSavedTokens)
    }

    func testConnectWithATokenReplacedWhileDevinCheckedItLeavesTheServiceDisconnected() async {
        let service = makeService(identityStatus: 200)

        try? await service.connect(token: "cog_old", isStillWanted: { false })

        XCTAssertEqual(service.connection, .disconnected)
    }

    func testConnectWithATokenReplacedWhileDevinCheckedItThrowsTokenReplaced() async {
        let service = makeService(identityStatus: 200)

        do {
            try await service.connect(token: "cog_old", isStillWanted: { false })
            XCTFail("A replaced token should throw")
        } catch {
            XCTAssertEqual(error as? DevinCloudService.ConnectError, .tokenReplaced)
        }
    }

    func testConnectWithATokenDevinRejectsThrowsTokenRejected() async {
        let service = makeService(identityStatus: 401)

        do {
            try await service.connect(token: "cog_bad")
            XCTFail("A rejected token should throw")
        } catch {
            XCTAssertEqual(error as? DevinCloudAPIError, .tokenRejected)
        }
    }

    func testCloudSessionShowsTheLastMessageSentToDevinAsItsPrompt() {
        let expectedPrompt = "Fix the icon"
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        service.show(makeTurn(prompt: "Fix the icon", replies: ["On it."]), ofSession: "a")

        XCTAssertEqual(shownSession("a")?.lastUserPrompt, expectedPrompt)
    }

    func testCloudSessionShowsDevinsRepliesToThatPrompt() {
        let expectedReplies = ["On it.", "Pushed the fix."]
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        service.show(makeTurn(prompt: "Fix the icon", replies: ["On it.", "Pushed the fix."]), ofSession: "a")

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), expectedReplies)
    }

    func testShowingTheSameTurnAgainAddsNoReplies() {
        let expectedReplies = ["On it."]
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        let turn = makeTurn(prompt: "Fix the icon", replies: ["On it."])
        service.show(turn, ofSession: "a")

        service.show(turn, ofSession: "a")

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), expectedReplies)
    }

    func testNewPromptReplacesThePreviousTurnsReplies() {
        let expectedReplies = ["Renamed it."]
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        service.show(makeTurn(prompt: "Fix the icon", replies: ["On it."]), ofSession: "a")

        service.show(makeTurn(prompt: "Rename it too", replies: ["Renamed it."]), ofSession: "a")

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), expectedReplies)
    }

    func testTurnWithMoreRepliesThanTheFeedKeepsShowsTheNewestTen() {
        let expectedReplies = (3...12).map { "reply \($0)" }
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        let turn = makeTurn(prompt: "Fix the icon", replies: (1...12).map { "reply \($0)" })
        service.show(turn, ofSession: "a")

        service.show(turn, ofSession: "a")

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), expectedReplies)
    }

    func testRepliesAreShownAgainAfterTheSessionGoesBackToWork() {
        let expectedReplies = ["On it."]
        let service = makeService()
        let turn = makeTurn(prompt: "Fix the icon", replies: ["On it."])
        service.apply([makeSession("a", detail: "waiting_for_user")], isFirstPoll: false)
        service.show(turn, ofSession: "a")
        service.apply([makeSession("a", detail: "working")], isFirstPoll: false)

        service.show(turn, ofSession: "a")

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), expectedReplies)
    }

    func testCloudSubagentShowsItsOwnPrompt() {
        let expectedPrompt = "Judge this finding"
        let service = makeService()
        service.apply(
            [makeSession("a", detail: "working"), makeSession("child", detail: "working", parent: "a")],
            isFirstPoll: true
        )

        service.show(makeTurn(prompt: "Judge this finding", replies: ["It is real."]), ofSession: "child")

        XCTAssertEqual(shownSession("a")?.feedSubagent(id: "child")?.prompt, expectedPrompt)
    }

    func testCloudSubagentShowsItsOwnReplies() {
        let expectedReplies = ["It is real."]
        let service = makeService()
        service.apply(
            [makeSession("a", detail: "working"), makeSession("child", detail: "working", parent: "a")],
            isFirstPoll: true
        )

        service.show(makeTurn(prompt: "Judge this finding", replies: ["It is real."]), ofSession: "child")

        XCTAssertEqual(shownSession("a")?.feedSubagent(id: "child")?.replies.map(\.text), expectedReplies)
    }

    func testCloudSubagentsConversationStaysOutOfItsParentsFeed() {
        let service = makeService()
        service.apply(
            [makeSession("a", detail: "working"), makeSession("child", detail: "working", parent: "a")],
            isFirstPoll: true
        )

        service.show(makeTurn(prompt: "Judge this finding", replies: ["It is real."]), ofSession: "child")

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), [])
    }

    func testPromptIsShownAgainWhenADismissedSessionComesBack() {
        let expectedPrompt = "Fix the icon"
        let service = makeService()
        let turn = makeTurn(prompt: "Fix the icon", replies: ["On it."])
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        service.show(turn, ofSession: "a")
        SessionStore.shared.dismissSession(sessionKey("a"))
        service.apply([makeSession("a", detail: "waiting_for_user")], isFirstPoll: false)

        service.show(turn, ofSession: "a")

        XCTAssertEqual(shownSession("a")?.lastUserPrompt, expectedPrompt)
    }

    func testShowingAnUnchangedSubagentConversationDoesNotRedrawItsParent() {
        let service = makeService()
        let turn = makeTurn(prompt: "Judge this finding", replies: ["It is real."])
        service.apply(
            [makeSession("a", detail: "working"), makeSession("child", detail: "working", parent: "a")],
            isFirstPoll: true
        )
        service.show(turn, ofSession: "child")
        let didChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = shownSession("a")?.activeSubagents
        } onChange: {
            didChange.withLock { $0 = true }
        }

        service.show(turn, ofSession: "child")

        XCTAssertFalse(didChange.withLock { $0 })
    }

    func testCloudPullRequestOutlastsTheGitBranchRefresh() async throws {
        let expectedPullRequest = GitPullRequest(number: 128, url: "https://github.com/acme/app/pull/128")
        let service = makeService()
        var session = makeSession("a", detail: "working")
        session.pullRequests = [.init(url: "https://github.com/acme/app/pull/128", state: "open")]
        service.apply([session], isFirstPoll: true)

        // Long enough for a branch lookup, were one started, to finish and clear the pull request.
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(shownSession("a")?.gitPullRequest, expectedPullRequest)
    }

    func testWorkingSessionThatFellAsleepIsWokenByTheNextPoll() {
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        shownSession("a")?.updateTask(.sleeping)

        service.apply([makeSession("a", detail: "working")], isFirstPoll: false)

        XCTAssertEqual(shownSession("a")?.task, .working)
    }

    func testWaitingSessionWithAWorkingSubagentIsWokenToIdle() {
        let service = makeService()
        let sessions = [makeSession("a", detail: "waiting_for_user"), makeSession("child", detail: "working", parent: "a")]
        service.apply(sessions, isFirstPoll: false)
        shownSession("a")?.updateTask(.sleeping)

        service.apply(sessions, isFirstPoll: false)

        XCTAssertEqual(shownSession("a")?.task, .idle)
    }

    func testWaitingSessionWithNothingWorkingStaysAsleep() {
        let service = makeService()
        service.apply([makeSession("a", detail: "waiting_for_user")], isFirstPoll: false)
        shownSession("a")?.updateTask(.sleeping)

        service.apply([makeSession("a", detail: "waiting_for_user")], isFirstPoll: false)

        XCTAssertEqual(shownSession("a")?.task, .sleeping)
    }

    func testSubagentTakesTheTitleItsChildSessionIsGivenLater() {
        let expectedSubagentTitles = ["Judge P1 on release"]
        let service = makeService()
        let parent = makeSession("a", detail: "working")
        service.apply([parent, makeSession("child", detail: "working", parent: "a")], isFirstPoll: true)

        service.apply(
            [parent, makeSession("child", detail: "working", title: "Judge P1 on release", parent: "a")],
            isFirstPoll: false
        )

        XCTAssertEqual(shownSession("a")?.activeSubagents.map(\.title), expectedSubagentTitles)
    }

    func testTokenMacOSDoesNotLetNotchiReadIsReportedNotAllowed() {
        tokenReadError = .notAllowed
        let service = makeService()

        service.startPolling()

        XCTAssertEqual(service.connection, .tokenUnreadable(.notAllowed))
    }

    func testTokenInALockedKeychainIsReportedLocked() {
        tokenReadError = .locked
        let service = makeService()
        defer { service.stopPolling() }

        service.startPolling()

        XCTAssertEqual(service.connection, .tokenUnreadable(.locked))
    }

    func testTokenInALockedKeychainConnectsOnceItIsUnlocked() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        tokenReadError = .locked
        let service = makeService(token: "cog_saved")
        defer { service.stopPolling() }
        service.startPolling()

        tokenReadError = nil

        while service.connection != .connected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(service.connection, .connected)
    }

    func testDisconnectThrowsWhenTheKeychainKeepsTheToken() {
        let service = makeService()
        keychainAcceptsChanges = false

        XCTAssertThrowsError(try service.disconnect()) { error in
            XCTAssertEqual(error as? DevinCloudService.ConnectError, .tokenNotRemoved)
        }
    }

    func testDisconnectKeepsTheCloudSessionsWhenTheKeychainKeepsTheToken() {
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        keychainAcceptsChanges = false

        try? service.disconnect()

        XCTAssertEqual(shownSession("a")?.task, .working)
    }

    func testRefreshShowsTheShownSessionsNewestExchange() async throws {
        let expectedReplies = ["Done."]
        let service = makeService()
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)

        try await service.refreshConversations(token: "cog_test", identity: Self.identity)

        XCTAssertEqual(shownSession("a")?.recentAssistantMessages.map(\.text), expectedReplies)
    }

    func testSubagentThatStoppedShowsTheReplyItFinishedWith() async throws {
        let expectedReplies = ["Done."]
        let service = makeService()
        let parent = makeSession("a", detail: "working")
        service.apply([parent, makeSession("child", detail: "working", parent: "a")], isFirstPoll: true)
        service.apply([parent, makeSession("child", status: "suspended", detail: "inactivity", parent: "a")], isFirstPoll: false)

        try await service.refreshConversations(token: "cog_test", identity: Self.identity)

        XCTAssertEqual(shownSession("a")?.feedSubagent(id: "child")?.replies.map(\.text), expectedReplies)
    }

    func testStoppedSubagentsConversationIsReadOnlyOnce() async throws {
        let expectedRequests = [
            "/v3/organizations/org_1/sessions/a/messages",
            "/v3/organizations/org_1/sessions/child/messages",
            "/v3/organizations/org_1/sessions/a/messages",
        ]
        let requests = OSAllocatedUnfairLock<[String]>(initialState: [])
        let service = makeService(recordingInto: requests)
        let parent = makeSession("a", detail: "working")
        service.apply([parent, makeSession("child", detail: "working", parent: "a")], isFirstPoll: true)
        service.apply([parent, makeSession("child", status: "suspended", detail: "inactivity", parent: "a")], isFirstPoll: false)
        try await service.refreshConversations(token: "cog_test", identity: Self.identity)

        try await service.refreshConversations(token: "cog_test", identity: Self.identity)

        XCTAssertEqual(requests.withLock { $0 }, expectedRequests)
    }

    func testStoppedSubagentsFinalReplyIsReadOnTheNextRefreshWhenTheFirstReadFails() async throws {
        let expectedReplies = ["Done."]
        let failingPaths = OSAllocatedUnfairLock<Set<String>>(initialState: [Self.childMessagesPath])
        let service = makeService(failingPaths: failingPaths)
        let parent = makeSession("a", detail: "working")
        service.apply([parent, makeSession("child", detail: "working", parent: "a")], isFirstPoll: true)
        service.apply([parent, makeSession("child", status: "suspended", detail: "inactivity", parent: "a")], isFirstPoll: false)
        try await service.refreshConversations(token: "cog_test", identity: Self.identity)
        failingPaths.withLock { $0 = [] }

        try await service.refreshConversations(token: "cog_test", identity: Self.identity)

        XCTAssertEqual(shownSession("a")?.feedSubagent(id: "child")?.replies.map(\.text), expectedReplies)
    }

    func testStoppedSubagentWhoseConversationCannotBeReadIsAskedForThreeTimes() async throws {
        let expectedChildReads = 3
        let requests = OSAllocatedUnfairLock<[String]>(initialState: [])
        let service = makeService(
            recordingInto: requests,
            failingPaths: OSAllocatedUnfairLock(initialState: [Self.childMessagesPath])
        )
        let parent = makeSession("a", detail: "working")
        service.apply([parent, makeSession("child", detail: "working", parent: "a")], isFirstPoll: true)
        service.apply([parent, makeSession("child", status: "suspended", detail: "inactivity", parent: "a")], isFirstPoll: false)

        for _ in 0..<5 {
            try await service.refreshConversations(token: "cog_test", identity: Self.identity)
        }

        XCTAssertEqual(requests.withLock { $0 }.filter { $0 == Self.childMessagesPath }.count, expectedChildReads)
    }

    private static let childMessagesPath = "/v3/organizations/org_1/sessions/child/messages"

    func testConversationOfADismissedSessionIsNotRead() async throws {
        let expectedRequests: [String] = []
        let requests = OSAllocatedUnfairLock<[String]>(initialState: [])
        let service = makeService(recordingInto: requests)
        service.apply([makeSession("a", detail: "working")], isFirstPoll: true)
        SessionStore.shared.dismissSession(sessionKey("a"))

        try await service.refreshConversations(token: "cog_test", identity: Self.identity)

        XCTAssertEqual(requests.withLock { $0 }, expectedRequests)
    }

    func testConversationOfASessionWaitingSinceLaunchIsNotRead() async throws {
        let expectedRequests: [String] = []
        let requests = OSAllocatedUnfairLock<[String]>(initialState: [])
        let service = makeService(recordingInto: requests)
        service.apply([makeSession("a", detail: "waiting_for_user")], isFirstPoll: true)

        try await service.refreshConversations(token: "cog_test", identity: Self.identity)

        XCTAssertEqual(requests.withLock { $0 }, expectedRequests)
    }

    private static let identity = DevinCloudIdentity(userId: "user-1", orgId: "org_1", sessionsOrgId: nil)
    /// One body that answers both `/v3/self` and a session's messages.
    private nonisolated static let identityAndMessages = #"""
        {"user_id": "user-1", "org_id": "org_1", "has_next_page": false, "items": [
          {"event_id": "m1", "source": "user", "message": "Fix it", "created_at": 10},
          {"event_id": "m2", "source": "devin", "message": "Done.", "created_at": 20}
        ]}
        """#

    private func makeTurn(prompt: String, replies: [String]) -> DevinCloudTurn {
        DevinCloudTurn(
            prompt: DevinCloudMessage(id: "prompt: \(prompt)", source: "user", text: prompt, createdAt: 100),
            replies: replies.enumerated().map { index, reply in
                DevinCloudMessage(id: "reply: \(reply)", source: "devin", text: reply, createdAt: 101 + index)
            }
        )
    }

    func testSpendCaughtUpOnAfterTimeAwayIsShownAtOnce() {
        let expectedChangeCount = 1
        let service = makeService()

        service.recordSpend(of: [makeSpendingSession("a", dollars: 12.5)], isCatchUp: true, now: Date())

        XCTAssertEqual(spendChangeCount, expectedChangeCount)
    }

    func testRoutineSpendIsLeftForTheCostStoresOwnTimer() {
        let expectedChangeCount = 0
        let service = makeService()

        service.recordSpend(of: [makeSpendingSession("a", dollars: 12.5)], isCatchUp: false, now: Date())

        XCTAssertEqual(spendChangeCount, expectedChangeCount)
    }

    func testFirstSessionListReachesBackAMonthAsACatchUp() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expectedStart = Date(timeIntervalSince1970: 1_800_000_000 - 30 * 86_400)

        let list = DevinCloudService.sessionList(at: now, lastListedAt: nil)

        XCTAssertEqual([list.start.timeIntervalSince1970, list.isCatchUp ? 1 : 0], [expectedStart.timeIntervalSince1970, 1])
    }

    func testSessionListSoonAfterTheLastReachesBackADayAndIsRoutine() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expectedStart = Date(timeIntervalSince1970: 1_800_000_000 - 10 - 86_400)

        let list = DevinCloudService.sessionList(at: now, lastListedAt: now.addingTimeInterval(-10))

        XCTAssertEqual([list.start.timeIntervalSince1970, list.isCatchUp ? 1 : 0], [expectedStart.timeIntervalSince1970, 0])
    }

    func testSessionListAfterThreeDaysAwayReachesBackToADayBeforeTheLastAsACatchUp() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expectedStart = Date(timeIntervalSince1970: 1_800_000_000 - 4 * 86_400)

        let list = DevinCloudService.sessionList(at: now, lastListedAt: now.addingTimeInterval(-3 * 86_400))

        XCTAssertEqual([list.start.timeIntervalSince1970, list.isCatchUp ? 1 : 0], [expectedStart.timeIntervalSince1970, 1])
    }

    func testSessionListAfterTwoMonthsAwayReachesBackNoFurtherThanAMonth() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expectedStart = Date(timeIntervalSince1970: 1_800_000_000 - 30 * 86_400)

        let list = DevinCloudService.sessionList(at: now, lastListedAt: now.addingTimeInterval(-60 * 86_400))

        XCTAssertEqual(list.start, expectedStart)
    }

    func testDisconnectRemovesTheRecordedSpend() throws {
        let expectedBuckets: DayModelBuckets = [:]
        let service = makeService()
        service.recordSpend(of: [makeSpendingSession("a", dollars: 12.5)], isCatchUp: false, now: Date())

        try service.disconnect()

        XCTAssertEqual(spendStore.buckets, expectedBuckets)
    }

    private func makeSpendingSession(_ id: String, dollars: Double) -> DevinCloudSession {
        DevinCloudSession(id: id, status: "running", createdAt: Int(Date().timeIntervalSince1970), mode: "fusion", onDemandUsage: dollars)
    }

    func testPollsEveryTenSecondsWhileASessionIsWorking() {
        let expectedInterval: Duration = .seconds(10)
        let tracked = track([makeSession("a", detail: "waiting_for_user"), makeSession("b", detail: "working")])

        XCTAssertEqual(DevinCloudService.pollInterval(following: tracked), expectedInterval)
    }

    func testPollsEveryTenSecondsWhileOnlyASubagentIsWorking() {
        let expectedInterval: Duration = .seconds(10)
        let tracked = track([makeSession("a", detail: "waiting_for_user"), makeSession("child", detail: "working", parent: "a")])

        XCTAssertEqual(DevinCloudService.pollInterval(following: tracked), expectedInterval)
    }

    func testPollsEveryThirtySecondsWhileSessionsOnlyWaitOnTheUser() {
        let expectedInterval: Duration = .seconds(30)
        let tracked = track([makeSession("a", detail: "waiting_for_user")])

        XCTAssertEqual(DevinCloudService.pollInterval(following: tracked), expectedInterval)
    }

    func testPollsEveryMinuteWhileNoSessionIsLive() {
        let expectedInterval: Duration = .seconds(60)
        let tracked = track([makeSession("a", status: "suspended", detail: "inactivity")])

        XCTAssertEqual(DevinCloudService.pollInterval(following: tracked), expectedInterval)
    }

    func testCloudSessionOpensInDevinsMacAppWhenJumpedTo() {
        let expectedURLs = ["devin://session/cba7940123456789cba7940123456789"]

        XCTAssertEqual(urlsOpenedByJumpingToACloudSession(isDevinsMacAppInstalled: true), expectedURLs)
    }

    func testCloudSessionNeverOpensInTheBrowserWhenDevinsMacAppIsNotInstalled() {
        let expectedURLs = ["devin://session/cba7940123456789cba7940123456789"]

        XCTAssertEqual(urlsOpenedByJumpingToACloudSession(isDevinsMacAppInstalled: false), expectedURLs)
    }

    /// Every URL the jump tried, in order; nothing opens Devin's link when its Mac app isn't installed.
    private func urlsOpenedByJumpingToACloudSession(isDevinsMacAppInstalled: Bool) -> [String] {
        let sessionId = "cba7940123456789cba7940123456789"
        let service = makeService()
        service.apply([makeSession(sessionId, detail: "working")], isFirstPoll: true)
        var openedURLs: [String] = []
        let jumpService = TerminalJumpService(openURL: { url in
            openedURLs.append(url.absoluteString)
            return isDevinsMacAppInstalled
        })

        _ = shownSession(sessionId).map(jumpService.jump)

        return openedURLs
    }

    /// A service whose events go straight to the session store; `identityStatus` is what Devin answers `/v3/self` with.
    private func makeService(
        identityStatus: Int = 200,
        token: String? = nil,
        recordingInto requests: OSAllocatedUnfairLock<[String]> = OSAllocatedUnfairLock(initialState: []),
        failingPaths: OSAllocatedUnfairLock<Set<String>> = OSAllocatedUnfairLock(initialState: [])
    ) -> DevinCloudService {
        let api = DevinCloudAPI(fetch: { request in
            let path = request.url?.path ?? ""
            requests.withLock { $0.append(path) }
            let response = try XCTUnwrap(HTTPURLResponse(
                url: request.url ?? DevinCloudAPI.baseURL,
                statusCode: failingPaths.withLock { $0.contains(path) } ? 500 : identityStatus,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(Self.identityAndMessages.utf8), response)
        })
        return DevinCloudService(
            api: api,
            readToken: { [weak self] () throws(KeychainReadError) in
                if let error = self?.tokenReadError { throw error }
                return token
            },
            saveToken: { [weak self] token in
                self?.savedTokens.append(token)
                return self?.keychainAcceptsChanges ?? false
            },
            sessionStore: .shared,
            handleEvent: { [weak self] event in
                self?.deliveredEvents.append(event.event)
                _ = SessionStore.shared.process(event)
            },
            spendStore: spendStore,
            onSpendChanged: { [weak self] in self?.spendChangeCount += 1 },
            lockedRetryInterval: .milliseconds(10)
        )
    }

    private func makeSession(
        _ id: String,
        status: String = "running",
        detail: String?,
        title: String? = nil,
        parent: String? = nil
    ) -> DevinCloudSession {
        DevinCloudSession(
            id: id,
            status: status,
            statusDetail: detail,
            title: title,
            parentSessionId: parent
        )
    }

    private func track(_ sessions: [DevinCloudSession]) -> [String: DevinCloudTrackedSession] {
        DevinCloudSessionDiff.changes(from: [:], to: sessions, isFirstPoll: false).tracked
    }

    private func sessionKey(_ id: String) -> ProviderSessionKey {
        ProviderSessionKey(provider: .devin, rawSessionId: id)
    }

    private func shownSession(_ id: String) -> SessionData? {
        SessionStore.shared.session(for: sessionKey(id))
    }
}
