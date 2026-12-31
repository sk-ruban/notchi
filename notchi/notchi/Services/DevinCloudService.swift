import Foundation

/// Follows the token owner's sessions on Devin's servers by polling Devin's API, and feeds what
/// changes to the same pipeline the local hooks use.
@MainActor
@Observable
final class DevinCloudService {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    static let shared = DevinCloudService()
    nonisolated static let tokenSettingsURL = URL(string: "https://app.devin.ai/settings")!

    enum Connection: Equatable {
        case disconnected
        case connected
        case tokenRejected
        /// A token is saved. notchi reads it again if the keychain was locked; otherwise only entering it again helps.
        case tokenUnreadable(KeychainReadError)
    }

    enum ConnectError: Error, Equatable {
        case tokenNotSaved
        case tokenNotRemoved
        /// The caller no longer wanted the token by the time Devin accepted it.
        case tokenReplaced
    }

    private(set) var connection: Connection = .disconnected

    // A working session can turn to the user at any moment; one already waiting only changes when they answer.
    private nonisolated static let workingPollInterval: Duration = .seconds(10)
    private nonisolated static let waitingPollInterval: Duration = .seconds(30)
    private nonisolated static let idlePollInterval: Duration = .seconds(60)
    // Devin documents a 429 but no limits or Retry-After, so back well off.
    private static let rateLimitedPollInterval: Duration = .seconds(300)
    // Devin suspends an idle session long before a day passes, so every live one was updated within it.
    private nonisolated static let liveSessionWindow: TimeInterval = 86_400
    private nonisolated static let spendHistoryDays = CostHistoryStore.defaultWindowDays
    private nonisolated static let spendHistoryWindow = TimeInterval(spendHistoryDays) * 86_400
    private static let processingStatus = "processing"
    private static let waitingForInputStatus = "waiting_for_input"
    private static let endedStatus = "ended"

    private let api: DevinCloudAPI
    private let readToken: () throws(KeychainReadError) -> String?
    private let saveToken: (String?) -> Bool
    private let sessionStore: SessionStore
    private let handleEvent: @MainActor (HookEvent) -> Void
    private let spendStore: DevinCloudSpendStore
    private let onSpendChanged: @MainActor () -> Void
    private let lockedRetryInterval: Duration
    private var pollTask: Task<Void, Never>?
    private var tracked: [String: DevinCloudTrackedSession] = [:]

    private struct Conversation {
        var turn = DevinCloudTurn()
        var resumeCursor: String?
        /// The session's `updatedAt` when its messages were last read to the end; nil until then.
        var readAt: Int?
    }

    private var conversations: [String: Conversation] = [:]
    private struct StoppedSubagent {
        let parentId: String
        var readsLeft = DevinCloudService.finalReadAttempts
    }

    // A conversation Devin won't let notchi read would otherwise be asked for on every poll.
    private static let finalReadAttempts = 3
    /// Subagents that stopped and whose conversation hasn't been read to its end since.
    private var stoppedSubagents: [String: StoppedSubagent] = [:]

    init(
        api: DevinCloudAPI = DevinCloudAPI(),
        readToken: @escaping () throws(KeychainReadError) -> String? = { try KeychainManager.getDevinCloudToken() },
        saveToken: @escaping (String?) -> Bool = { KeychainManager.setDevinCloudToken($0) },
        sessionStore: SessionStore = .shared,
        handleEvent: @escaping @MainActor (HookEvent) -> Void = { NotchiStateMachine.shared.handleEvent($0) },
        spendStore: DevinCloudSpendStore = .shared,
        onSpendChanged: @escaping @MainActor () -> Void = { Task { await CostHistoryStore.sharedDevin.refresh() } },
        lockedRetryInterval: Duration = KeychainManager.lockedRetryInterval
    ) {
        self.api = api
        self.readToken = readToken
        self.saveToken = saveToken
        self.sessionStore = sessionStore
        self.handleEvent = handleEvent
        self.spendStore = spendStore
        self.onSpendChanged = onSpendChanged
        self.lockedRetryInterval = lockedRetryInterval
    }

    func startPolling() {
        guard pollTask == nil else { return }
        do {
            guard let token = try readToken() else {
                connection = .disconnected
                return
            }
            startPolling(token: token, identity: nil)
        } catch {
            connection = .tokenUnreadable(error)
            guard error == .locked else { return }
            pollTask = Task {
                try? await Task.sleep(for: lockedRetryInterval)
                guard !Task.isCancelled else { return }
                pollTask = nil
                startPolling()
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Checks the token with Devin before saving it; throws `DevinCloudAPIError` when Devin refuses it or can't be reached.
    /// `isStillWanted` is asked once Devin accepts it, so a token replaced while Devin checked it isn't saved.
    func connect(token: String, isStillWanted: () -> Bool = { true }) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = try await api.identity(token: token)
        guard isStillWanted() else { throw ConnectError.tokenReplaced }
        guard saveToken(token) else { throw ConnectError.tokenNotSaved }
        stopPolling()
        startPolling(token: token, identity: identity)
    }

    /// Throws, and stays connected, when the Keychain keeps the token: the next launch would reconnect with it.
    func disconnect() throws {
        guard saveToken(nil) else { throw ConnectError.tokenNotRemoved }
        stopPolling()
        apply([], isFirstPoll: false)
        conversations = [:]
        stoppedSubagents = [:]
        spendStore.clear()
        onSpendChanged()
        connection = .disconnected
    }

    private func startPolling(token: String, identity: DevinCloudIdentity?) {
        connection = .connected
        pollTask = Task { await poll(token: token, identity: identity) }
    }

    private func poll(token: String, identity knownIdentity: DevinCloudIdentity?) async {
        var identity = knownIdentity
        var isFirstPoll = true
        while !Task.isCancelled {
            var interval = Self.idlePollInterval
            let now = Date()
            var isCatchingUp = false
            do {
                let owner: DevinCloudIdentity
                if let identity {
                    owner = identity
                } else {
                    owner = try await api.identity(token: token)
                    identity = owner
                }
                spendStore.setOwner("\(owner.organizationId ?? "")/\(owner.userId ?? "")")
                let list = Self.sessionList(at: now, lastListedAt: spendStore.lastListedAt)
                isCatchingUp = list.isCatchUp
                let sessions = try await api.sessions(token: token, identity: owner, updatedAfter: list.start)
                guard !Task.isCancelled else { return }
                apply(sessions, isFirstPoll: isFirstPoll)
                isFirstPoll = false
                recordSpend(of: sessions, isCatchUp: isCatchingUp, now: now)
                interval = Self.pollInterval(following: tracked)
                try await refreshConversations(token: token, identity: owner)
            } catch DevinCloudAPIError.incompleteList where isCatchingUp {
                // More sessions to catch up on than can be listed: follow the last day's at once,
                // and let spend build up from here on.
                spendStore.skipCatchUp(at: now)
                continue
            } catch DevinCloudAPIError.tokenRejected {
                guard !Task.isCancelled else { return }
                apply([], isFirstPoll: false)
                connection = .tokenRejected
                pollTask = nil
                return
            } catch DevinCloudAPIError.rateLimited {
                interval = Self.rateLimitedPollInterval
            } catch {
                // Offline or a server error: keep what's shown and ask again next time.
            }
            try? await Task.sleep(for: interval)
        }
    }

    /// Where a session list starts. It reaches back a day before the last list notchi read, so spend
    /// from while it was quit, asleep or offline isn't missed, and never past a month, which keeps it
    /// within the pages notchi reads. A list that has more than the usual day to cover is a catch-up.
    nonisolated static func sessionList(at now: Date, lastListedAt: Date?) -> (start: Date, isCatchUp: Bool) {
        let historyStart = now.addingTimeInterval(-spendHistoryWindow)
        guard let lastListedAt else { return (historyStart, true) }
        return (
            max(historyStart, lastListedAt.addingTimeInterval(-liveSessionWindow)),
            now.timeIntervalSince(lastListedAt) > liveSessionWindow
        )
    }

    func recordSpend(of sessions: [DevinCloudSession], isCatchUp: Bool, now: Date) {
        spendStore.record(
            sessions,
            isCatchUp: isCatchUp,
            now: now,
            calendar: .autoupdatingCurrent,
            windowDays: Self.spendHistoryDays
        )
        // A working session's total moves on every poll, and the cost store reads the ledger on its
        // own timer; only spend caught up on after time away is worth showing at once.
        if isCatchUp {
            onSpendChanged()
        }
    }

    nonisolated static func pollInterval(following tracked: [String: DevinCloudTrackedSession]) -> Duration {
        if tracked.values.contains(where: { $0.activity == .working }) {
            return workingPollInterval
        }
        return tracked.isEmpty ? idlePollInterval : waitingPollInterval
    }

    func apply(_ sessions: [DevinCloudSession], isFirstPoll: Bool) {
        let result = DevinCloudSessionDiff.changes(from: tracked, to: sessions, isFirstPoll: isFirstPoll)
        tracked = result.tracked
        for change in result.changes {
            deliver(change)
        }
        // A title or pull request can change without the session's activity changing.
        for (id, entry) in tracked {
            guard let parentId = entry.parentId else {
                if shownCloudSession(id: id) != nil {
                    sessionStore.updateDevinCloudSession(entry.session.info, for: Self.sessionKey(id: id))
                }
                continue
            }
            if let title = entry.session.title,
               let parent = shownCloudSession(id: parentId),
               let subagent = parent.subagents[id],
               subagent.description != title {
                parent.linkSubagentSpawn(toolUseId: nil, agentId: id, type: nil, description: title)
            }
        }
        keepBusySessionsAwake()
    }

    /// A session falls asleep five minutes after its last event, and a poll that finds it still
    /// working, or one of its subagents working, sends none.
    private func keepBusySessionsAwake() {
        let busySessionIds = Set(tracked.values.filter { $0.activity == .working }.map { $0.parentId ?? $0.session.id })
        for id in busySessionIds {
            guard let session = shownCloudSession(id: id) else { continue }
            if session.task == .sleeping {
                session.updateTask(session.isProcessing ? .working : .idle)
            }
            session.resetSleepTimer()
        }
    }

    /// Reads the messages of each shown session Devin has updated since the last read, then shows its newest exchange.
    func refreshConversations(token: String, identity: DevinCloudIdentity) async throws {
        conversations = conversations.filter { tracked[$0.key] != nil || stoppedSubagents[$0.key] != nil }
        for (id, entry) in tracked.sorted(by: { $0.key < $1.key })
        where showsConversation(ofSession: id, under: entry.parentId) {
            try await readConversation(ofSession: id, updatedAt: entry.session.updatedAt, token: token, identity: identity)
            // Shown on every poll: going back to work clears the feed without Devin updating the session.
            show(conversations[id]?.turn ?? DevinCloudTurn(), ofSession: id, under: entry.parentId)
        }
        // A subagent's last reply arrives with the change that stops it, after it is no longer followed.
        // It stays queued until that read reaches the end of its conversation.
        for (id, stopped) in stoppedSubagents.sorted(by: { $0.key < $1.key }) {
            var isSettled = true
            if showsConversation(ofSession: id, under: stopped.parentId) {
                let reachedEnd = try await readConversation(ofSession: id, updatedAt: nil, token: token, identity: identity)
                show(conversations[id]?.turn ?? DevinCloudTurn(), ofSession: id, under: stopped.parentId)
                isSettled = reachedEnd || stopped.readsLeft <= 1
            }
            if isSettled {
                conversations[id] = nil
                stoppedSubagents[id] = nil
            } else {
                stoppedSubagents[id]?.readsLeft -= 1
            }
        }
    }

    /// Reading a conversation nothing shows (a dismissed session, one the local hooks follow, one
    /// waiting since launch) would only spend requests and hold up the next poll.
    private func showsConversation(ofSession id: String, under parentId: String?) -> Bool {
        guard let parentId else { return shownCloudSession(id: id) != nil }
        return shownCloudSession(id: parentId)?.feedSubagent(id: id) != nil
    }

    /// `updatedAt` is the session's, or nil to read whatever it says. Returns whether the
    /// conversation is now read to its end.
    @discardableResult
    private func readConversation(
        ofSession id: String,
        updatedAt: Int?,
        token: String,
        identity: DevinCloudIdentity
    ) async throws -> Bool {
        var conversation = conversations[id] ?? Conversation()
        guard conversation.readAt == nil || conversation.readAt != updatedAt else { return true }
        let read: DevinCloudMessagesRead
        do {
            read = try await api.messages(token: token, identity: identity, sessionId: id, after: conversation.resumeCursor)
        } catch DevinCloudAPIError.rateLimited {
            throw DevinCloudAPIError.rateLimited
        } catch {
            // One unreadable conversation, even a forbidden one, doesn't stop the session being followed.
            return false
        }
        try Task.checkCancellation()
        conversation.turn = .latest(in: read.messages, continuing: conversation.turn, keeping: SessionData.maxAssistantMessages)
        conversation.resumeCursor = read.resumeCursor
        conversation.readAt = read.reachedEnd ? updatedAt : nil
        conversations[id] = conversation
        return read.reachedEnd
    }

    func show(_ turn: DevinCloudTurn, ofSession id: String) {
        guard let entry = tracked[id] else { return }
        show(turn, ofSession: id, under: entry.parentId)
    }

    private func show(_ turn: DevinCloudTurn, ofSession id: String, under parentId: String?) {
        let replies = turn.replies.map { reply in
            AssistantMessage(id: reply.id, text: reply.text, timestamp: Date(timeIntervalSince1970: TimeInterval(reply.createdAt)))
        }
        if let parentId {
            shownCloudSession(id: parentId)?
                .showSubagentConversation(id: id, prompt: turn.prompt?.text, replies: replies)
        } else {
            shownCloudSession(id: id)?
                .showConversation(promptId: turn.prompt?.id, prompt: turn.prompt?.text, replies: replies)
        }
    }

    private func deliver(_ change: DevinCloudChange) {
        switch change {
        case .working(let session):
            send(.userPromptSubmitted, status: Self.processingStatus, to: session)
        case .waitingForUser(let session):
            send(.stop, status: Self.waitingForInputStatus, to: session)
        case .ended(let sessionId):
            // Ending a session the user already dismissed would bring it back for a moment.
            guard shownCloudSession(id: sessionId) != nil else { return }
            handleEvent(HookEvent(
                provider: .devin,
                rawSessionId: sessionId,
                transcriptPath: nil,
                cwd: "",
                event: .sessionEnded,
                status: Self.endedStatus
            ))
        case .subagentStarted(let subagent, let parent):
            stoppedSubagents[subagent.id] = nil
            send(.subagentStarted, status: Self.processingStatus, to: parent, agentId: subagent.id)
        case .subagentStopped(let subagentId, let parent):
            guard shownCloudSession(id: parent.id) != nil else { return }
            stoppedSubagents[subagentId] = StoppedSubagent(parentId: parent.id)
            send(.subagentStop, status: Self.processingStatus, to: parent, agentId: subagentId)
        }
    }

    private func send(_ event: NormalizedAgentEvent, status: String, to session: DevinCloudSession, agentId: String? = nil) {
        // A session the local hooks already follow stays theirs.
        if let shown = sessionStore.session(for: Self.sessionKey(id: session.id)), shown.devinCloudSession == nil {
            return
        }
        handleEvent(HookEvent(
            provider: .devin,
            rawSessionId: session.id,
            transcriptPath: nil,
            cwd: "",
            event: event,
            status: status,
            agentId: agentId,
            devinCloudSession: session.info
        ))
    }

    private func shownCloudSession(id: String) -> SessionData? {
        guard let session = sessionStore.session(for: Self.sessionKey(id: id)), session.devinCloudSession != nil else {
            return nil
        }
        return session
    }

    private static func sessionKey(id: String) -> ProviderSessionKey {
        ProviderSessionKey(provider: .devin, rawSessionId: id)
    }
}
