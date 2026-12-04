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
    }

    enum ConnectError: Error {
        case tokenNotSaved
    }

    private(set) var connection: Connection = .disconnected

    // A working session can turn to the user at any moment; one already waiting only changes when they answer.
    private static let workingPollInterval: Duration = .seconds(10)
    private static let waitingPollInterval: Duration = .seconds(30)
    private static let idlePollInterval: Duration = .seconds(60)
    // Devin documents a 429 but no limits or Retry-After, so back well off.
    private static let rateLimitedPollInterval: Duration = .seconds(300)
    // Devin suspends an idle session long before a day passes, so every live one was updated within it.
    private static let liveSessionWindow: TimeInterval = 86_400
    private static let processingStatus = "processing"
    private static let waitingForInputStatus = "waiting_for_input"
    private static let endedStatus = "ended"

    private let api: DevinCloudAPI
    private let readToken: () -> String?
    private let saveToken: (String?) -> Bool
    private let sessionStore: SessionStore
    private let handleEvent: @MainActor (HookEvent) -> Void
    private var pollTask: Task<Void, Never>?
    private var tracked: [String: DevinCloudTrackedSession] = [:]

    private struct Conversation {
        var turn = DevinCloudTurn()
        var resumeCursor: String?
        /// The session's `updatedAt` when its messages were last read to the end; nil until then.
        var readAt: Int?
    }

    private var conversations: [String: Conversation] = [:]

    init(
        api: DevinCloudAPI = DevinCloudAPI(),
        readToken: @escaping () -> String? = { KeychainManager.getDevinCloudToken() },
        saveToken: @escaping (String?) -> Bool = { KeychainManager.setDevinCloudToken($0) },
        sessionStore: SessionStore = .shared,
        handleEvent: @escaping @MainActor (HookEvent) -> Void = { NotchiStateMachine.shared.handleEvent($0) }
    ) {
        self.api = api
        self.readToken = readToken
        self.saveToken = saveToken
        self.sessionStore = sessionStore
        self.handleEvent = handleEvent
    }

    func startPolling() {
        guard pollTask == nil, let token = readToken() else { return }
        startPolling(token: token, identity: nil)
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Checks the token with Devin before saving it; throws `DevinCloudAPIError` when Devin refuses it or can't be reached.
    func connect(token: String) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = try await api.identity(token: token)
        guard saveToken(token) else { throw ConnectError.tokenNotSaved }
        stopPolling()
        startPolling(token: token, identity: identity)
    }

    func disconnect() {
        stopPolling()
        apply([], isFirstPoll: false)
        conversations = [:]
        _ = saveToken(nil)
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
            do {
                let owner: DevinCloudIdentity
                if let identity {
                    owner = identity
                } else {
                    owner = try await api.identity(token: token)
                    identity = owner
                }
                let sessions = try await api.sessions(
                    token: token,
                    identity: owner,
                    updatedAfter: Date().addingTimeInterval(-Self.liveSessionWindow)
                )
                guard !Task.isCancelled else { return }
                apply(sessions, isFirstPoll: isFirstPoll)
                isFirstPoll = false
                interval = Self.pollInterval(following: tracked)
                try await refreshConversations(token: token, identity: owner)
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
        for (id, entry) in tracked where entry.parentId == nil && shownCloudSession(id: id) != nil {
            sessionStore.updateDevinCloudSession(entry.session.info, for: Self.sessionKey(id: id))
        }
    }

    /// Reads the messages of each followed session Devin has updated since the last read, then shows its newest exchange.
    private func refreshConversations(token: String, identity: DevinCloudIdentity) async throws {
        conversations = conversations.filter { tracked[$0.key] != nil }
        for (id, entry) in tracked.sorted(by: { $0.key < $1.key }) {
            var conversation = conversations[id] ?? Conversation()
            if conversation.readAt == nil || conversation.readAt != entry.session.updatedAt {
                do {
                    let read = try await api.messages(
                        token: token,
                        identity: identity,
                        sessionId: id,
                        after: conversation.resumeCursor
                    )
                    guard !Task.isCancelled else { return }
                    conversation.turn = .latest(
                        in: read.messages,
                        continuing: conversation.turn,
                        keeping: SessionData.maxAssistantMessages
                    )
                    conversation.resumeCursor = read.resumeCursor
                    conversation.readAt = read.reachedEnd ? entry.session.updatedAt : nil
                } catch DevinCloudAPIError.rateLimited {
                    throw DevinCloudAPIError.rateLimited
                } catch {
                    // One unreadable conversation, even a forbidden one, doesn't stop the session being followed.
                }
            }
            conversations[id] = conversation
            // Shown on every poll: going back to work clears the feed without Devin updating the session.
            show(conversation.turn, ofSession: id)
        }
    }

    func show(_ turn: DevinCloudTurn, ofSession id: String) {
        guard let entry = tracked[id] else { return }
        let replies = turn.replies.map { reply in
            AssistantMessage(id: reply.id, text: reply.text, timestamp: Date(timeIntervalSince1970: TimeInterval(reply.createdAt)))
        }
        if let parentId = entry.parentId {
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
            send(.subagentStarted, status: Self.processingStatus, to: parent, agentId: subagent.id)
            if let title = subagent.title {
                shownCloudSession(id: parent.id)?
                    .linkSubagentSpawn(toolUseId: nil, agentId: subagent.id, type: nil, description: title)
            }
        case .subagentStopped(let subagentId, let parent):
            guard shownCloudSession(id: parent.id) != nil else { return }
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
