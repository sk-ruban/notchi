import Foundation

/// Follows the threads T3 Code runs on another Mac over its live feed, and feeds what changes to the
/// same pipeline the local hooks use. The same feed tells what the agents use and spend.
@MainActor
@Observable
final class T3RemoteService {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    static let shared = T3RemoteService()

    enum Status: Equatable {
        case notPaired
        case connecting
        case connected
        /// notchi keeps trying.
        case unreachable
        /// T3 Code no longer accepts the sign-in, so only pairing again helps.
        case signInEnded
        /// A pairing is saved. notchi reads it again if the keychain was locked; otherwise only pairing again helps.
        case pairingUnreadable(KeychainReadError)

        var needsPairing: Bool { [.notPaired, .signInEnded, .pairingUnreadable(.notAllowed)].contains(self) }
    }

    private(set) var status: Status = .notPaired
    private(set) var machineName: String?
    let usage: T3RemoteUsage
    /// Whether the usage page is open. Only then is T3 Code asked for newer numbers: to read a plan's limits, it
    /// has to start the agent.
    var isUsageShown = false {
        didSet {
            guard isUsageShown, !oldValue else { return }
            Task {
                await usage.localAccountsDidChange()
                if let connection { try? await refreshUsage(over: connection) }
            }
        }
    }

    nonisolated static let defaultRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]
    nonisolated static let defaultHeartbeatInterval: Duration = .seconds(15)
    nonisolated static let defaultRenewalInterval: Duration = .seconds(86_400)
    /// As often as T3 Code's own usage page does by itself.
    private static let limitsRefreshInterval: Duration = .seconds(300)
    /// As often as notchi counts this Mac's own spend.
    private static let spendRefreshInterval: Duration = .seconds(90)
    private static let processingStatus = "processing"
    private static let waitingForInputStatus = "waiting_for_input"
    private static let endedStatus = "ended"

    private let api: T3RemoteAPI
    private let readPairing: () throws(KeychainReadError) -> T3RemotePairing?
    private let savePairing: (T3RemotePairing?) -> Bool
    private let isKeychainLocked: () -> Bool
    private let localEnvironmentId: () -> String?
    private let sessionStore: SessionStore
    private let handleEvent: @MainActor (HookEvent) -> Void
    private let retryDelays: [Duration]
    private let heartbeatInterval: Duration
    private let renewalInterval: Duration
    private let lockedRetryInterval: Duration
    private var connectionTask: Task<Void, Never>?
    private var connection: T3RemoteConnection?
    private var limitsAskedAt: ContinuousClock.Instant?
    private var spendAskedAt: ContinuousClock.Instant?
    /// Connections in a row that didn't last until their first heartbeat.
    private var failedAttempts = 0
    private var environmentId = ""
    private var threads: [String: T3RemoteThread] = [:]
    private var tracked: [String: T3RemoteTrackedThread] = [:]
    private var conversations: [String: T3RemoteConversation] = [:]

    init(
        api: T3RemoteAPI = T3RemoteAPI(),
        readPairing: @escaping () throws(KeychainReadError) -> T3RemotePairing? = { try KeychainManager.getT3RemotePairing() },
        savePairing: @escaping (T3RemotePairing?) -> Bool = { KeychainManager.setT3RemotePairing($0) },
        isKeychainLocked: @escaping () -> Bool = { KeychainManager.isLocked },
        localEnvironmentId: @escaping () -> String? = { T3ThreadOpener.localEnvironmentId() },
        sessionStore: SessionStore = .shared,
        usage: T3RemoteUsage = T3RemoteUsage(),
        handleEvent: @escaping @MainActor (HookEvent) -> Void = { NotchiStateMachine.shared.handleEvent($0) },
        retryDelays: [Duration] = T3RemoteService.defaultRetryDelays,
        heartbeatInterval: Duration = T3RemoteService.defaultHeartbeatInterval,
        renewalInterval: Duration = T3RemoteService.defaultRenewalInterval,
        lockedRetryInterval: Duration = KeychainManager.lockedRetryInterval
    ) {
        self.api = api
        self.readPairing = readPairing
        self.savePairing = savePairing
        self.isKeychainLocked = isKeychainLocked
        self.localEnvironmentId = localEnvironmentId
        self.sessionStore = sessionStore
        self.usage = usage
        self.handleEvent = handleEvent
        self.retryDelays = retryDelays
        self.heartbeatInterval = heartbeatInterval
        self.renewalInterval = renewalInterval
        self.lockedRetryInterval = lockedRetryInterval
    }

    func start() {
        guard connectionTask == nil else { return }
        do {
            guard let pairing = try readPairing() else {
                status = .notPaired
                return
            }
            start(pairing)
        } catch {
            status = .pairingUnreadable(error)
            guard error == .locked else { return }
            connectionTask = Task {
                try? await Task.sleep(for: lockedRetryInterval)
                guard !Task.isCancelled else { return }
                connectionTask = nil
                start()
            }
        }
    }

    func stop() {
        connectionTask?.cancel()
        connectionTask = nil
    }

    /// Spends the code, so it only does once everything that can fail without it has passed.
    func pair(address: String, code: String) async throws {
        let savedAddress = try T3RemoteAddress.baseURL(from: address)
        let address = try await api.resolve(savedAddress)
        let environment = try await api.environment(at: address)
        guard environment.environmentId != localEnvironmentId() else { throw T3RemoteError.thisMac }
        guard environment.orchestrationProtocolVersion == T3RemoteAPI.protocolVersion,
              environment.capabilities?.accessTokenRenewal == true else { throw T3RemoteError.unsupportedVersion }
        guard !isKeychainLocked() else { throw T3RemoteError.keychainLocked }

        let key = T3DeviceKey()
        let token = try await api.signIn(code: T3PairingLink.code(in: code), at: address, key: key)
        let pairing = T3RemotePairing(
            address: savedAddress,
            environmentId: environment.environmentId,
            machineName: environment.label,
            deviceKey: key.rawRepresentation,
            token: token.value
        )
        guard savePairing(pairing) else { throw T3RemoteError.pairingNotSaved }
        stop()
        endSessions()
        start(pairing)
    }

    /// Throws, and stays paired, when the Keychain keeps the sign-in: the next launch would connect with it.
    func unpair() throws {
        guard savePairing(nil) else { throw T3RemoteError.pairingNotRemoved }
        stop()
        endSessions()
        usage.forget()
        status = .notPaired
        machineName = nil
    }

    private func start(_ pairing: T3RemotePairing) {
        environmentId = pairing.environmentId
        machineName = pairing.machineName
        status = .connecting
        connectionTask = Task { await stayConnected(to: pairing) }
    }

    // MARK: - Connection

    private func stayConnected(to pairing: T3RemotePairing) async {
        failedAttempts = 0
        await usage.open(owner: pairing.environmentId)
        while !Task.isCancelled {
            do {
                try await follow(pairing)
            } catch T3RemoteError.signInRejected {
                guard !Task.isCancelled else { return }
                endSessions()
                status = .signInEnded
                connectionTask = nil
                return
            } catch {
                // Asleep, offline or restarting: keep what's shown and try again.
            }
            guard !Task.isCancelled else { return }
            status = .unreachable
            try? await Task.sleep(for: retryDelays[min(failedAttempts, retryDelays.count - 1)])
            failedAttempts += 1
        }
    }

    /// Returns only by throwing, when the connection is lost or the sign-in ends.
    private func follow(_ pairing: T3RemotePairing) async throws {
        let address = try await api.resolve(pairing.address)
        let token = try await api.renewToken(of: pairing, at: address)
        let socket = try await api.connect(to: pairing, at: address, token: token.value)
        let connection = T3RemoteConnection(socket: socket, canReadSpend: token.canReadSpend)
        self.connection = connection
        usage.canReadSpend = token.canReadSpend
        // The answers to what was asked over the last connection may never have come.
        limitsAskedAt = nil
        spendAskedAt = nil
        defer {
            // Pairing again may already have opened the next one.
            if self.connection === connection { self.connection = nil }
        }
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.receiveUpdates(from: connection) }
                group.addTask { try await self.keepAlive(connection) }
                group.addTask { try await self.keepSignedIn(to: pairing, at: address) }
                defer {
                    // Closing frees the task still waiting for a message, which cancelling doesn't.
                    socket.close()
                    group.cancelAll()
                }
                try await group.next()
            }
        } onCancel: {
            socket.close()
        }
    }

    private func receiveUpdates(from connection: T3RemoteConnection) async throws {
        try await connection.followThreadList()
        try await connection.followAgents()
        try await isUsageShown ? refreshUsage(over: connection) : askForSpend(over: connection)
        while true {
            let updates = try await connection.nextUpdates()
            try Task.checkCancellation()
            apply(updates)
            await updateUsage(updates)
            try await connection.followTimelines(of: timelinesToFollow)
        }
    }

    private func keepAlive(_ connection: T3RemoteConnection) async throws {
        while true {
            try await Task.sleep(for: heartbeatInterval)
            // Every ping gets an answer, so two silent rounds mean nobody is there.
            guard connection.lastHeardAt.duration(to: .now) < heartbeatInterval * 2 else { throw T3RemoteError.connectionLost }
            failedAttempts = 0
            keepActiveSessionsAwake()
            connection.retryEndedTimelines()
            // A session dismissed since the last change no longer needs its timeline.
            try await connection.followTimelines(of: timelinesToFollow)
            try await connection.ping()
            if isUsageShown {
                try await refreshUsage(over: connection)
            }
        }
    }

    /// T3 Code ends a sign-in nobody has renewed for 30 days, even one that stayed connected all along.
    private func keepSignedIn(to pairing: T3RemotePairing, at address: URL) async throws {
        while true {
            try await Task.sleep(for: renewalInterval)
            do {
                _ = try await api.renewToken(of: pairing, at: address)
            } catch T3RemoteError.signInRejected {
                throw T3RemoteError.signInRejected
            } catch {
                // One missed renewal leaves weeks to try again.
            }
        }
    }

    // MARK: - Usage

    private func updateUsage(_ updates: [T3RemoteUpdate]) async {
        for update in updates {
            switch update {
            case .agents(let agents): await usage.update(agents)
            case .spend(let spend): await usage.record(spend)
            default: break
            }
        }
    }

    private func refreshUsage(over connection: T3RemoteConnection) async throws {
        if Self.isDue(limitsAskedAt, every: Self.limitsRefreshInterval) {
            limitsAskedAt = .now
            try await connection.refreshLimits()
        }
        try await askForSpend(over: connection)
    }

    /// For as far back as the usage page reaches.
    private func askForSpend(over connection: T3RemoteConnection) async throws {
        guard connection.canReadSpend, Self.isDue(spendAskedAt, every: Self.spendRefreshInterval) else { return }
        spendAskedAt = .now
        let timeZone = TimeZone.autoupdatingCurrent
        let today = Date()
        let firstDay = CostWindow.year.start(today: today, calendar: .autoupdatingCurrent)
        // T3 Code names days in the Gregorian calendar, whatever this Mac uses.
        let dayFormat = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
        try await connection.askForSpend(
            from: firstDay.formatted(dayFormat),
            through: today.formatted(dayFormat),
            timeZone: timeZone.identifier
        )
    }

    private static func isDue(_ askedAt: ContinuousClock.Instant?, every interval: Duration) -> Bool {
        askedAt.map { $0.duration(to: .now) >= interval } ?? true
    }

    // MARK: - Threads

    func apply(_ updates: [T3RemoteUpdate]) {
        var isListChanged = false
        for update in updates {
            switch update {
            case .list(let listedThreads):
                // notchi puts away a session that slept too long, as when this Mac was asleep. Forgetting its
                // thread brings it back if that is still busy.
                tracked = tracked.filter { id, entry in shownSession(ofThread: entry.parentId ?? id) != nil }
                threads = Dictionary(listedThreads.map { ($0.id, $0) }) { _, newer in newer }
                status = .connected
                isListChanged = true
            case .thread(let thread):
                threads[thread.id] = thread
                isListChanged = true
            case .threadRemoved(let id):
                threads[id] = nil
                isListChanged = true
            case .timeline(let threadId, let items):
                updateConversation(ofThread: threadId) { $0.catchUp(on: items) }
            case .item(let item):
                if conversations[item.threadId] != nil {
                    updateConversation(ofThread: item.threadId) { $0.apply(item) }
                }
            case .rolledBack, .agents, .spend, .other:
                break
            }
        }
        if isListChanged {
            applyThreads()
        }
    }

    private func applyThreads() {
        let next = T3RemoteThreadDiff.trackedThreads(in: threads, at: Date())
        let changes = T3RemoteThreadDiff.changes(from: tracked, to: next)
        tracked = next
        changes.forEach(deliver)

        for (id, entry) in tracked where entry.parentId == nil {
            guard let session = shownSession(ofThread: id) else { continue }
            sessionStore.updateT3RemoteThread(info(of: entry.thread), for: session.sessionKey)
            showSubagents(of: entry.thread, in: session)
            // Going back to work clears the feed without the conversation changing.
            ([id] + session.feedSubagents.map(\.id)).forEach(showConversation)
            // Work left to the user is on the thread itself, not in its timeline.
            showOpenRequests(ofThread: id)
        }
        keepActiveSessionsAwake()
        let followedThreadIds = timelinesToFollow
        conversations = conversations.filter { followedThreadIds.contains($0.key) }
    }

    /// As with local sessions, a dismissed thread comes back with the next thing it does, unless that leaves
    /// the user nothing to look at.
    private func deliver(_ change: T3RemoteChange) {
        switch change {
        case .working(let thread):
            send(.userPromptSubmitted, status: Self.processingStatus, to: thread)
        case .startedAnotherRun(let thread):
            // Its timeline brings the new prompt; this only brings back a session dismissed during the last run.
            if shownSession(ofThread: thread.id) == nil {
                send(.userPromptSubmitted, status: Self.processingStatus, to: thread)
            }
        case .resumed(let thread):
            guard let session = shownSession(ofThread: thread.id) else {
                return send(.userPromptSubmitted, status: Self.processingStatus, to: thread)
            }
            settle(session, isWorking: true)
        case .waitingForUser(let thread):
            send(.permissionRequest, status: Self.waitingForInputStatus, to: thread)
            // The stock question gives way to the agent's own, from its timeline.
            shownSession(ofThread: thread.id)?.clearPendingQuestions()
        case .finished(let thread) where thread.endedWithoutResult:
            if let session = shownSession(ofThread: thread.id) {
                settle(session, isWorking: false)
            }
        case .finished(let thread):
            send(.stop, status: Self.waitingForInputStatus, to: thread)
        case .ended(let thread):
            // Ending a session the user already dismissed would bring it back for a moment.
            guard shownSession(ofThread: thread.id, provider: thread.provider) != nil else { return }
            send(.sessionEnded, status: Self.endedStatus, to: thread)
        }
    }

    /// Moves a session on without the sound or the cleared feed an event brings.
    private func settle(_ session: SessionData, isWorking: Bool) {
        session.clearPendingQuestions()
        session.updateTask(isWorking ? .working : .idle)
        session.updateProcessingState(isProcessing: isWorking)
        session.resetSleepTimer()
    }

    private func send(_ event: NormalizedAgentEvent, status: String, to thread: T3RemoteThread, agentId: String? = nil) {
        guard let provider = thread.provider else { return }
        handleEvent(HookEvent(
            provider: provider,
            rawSessionId: thread.id,
            transcriptPath: nil,
            cwd: "",
            event: event,
            status: status,
            agentId: agentId,
            t3RemoteThread: info(of: thread)
        ))
    }

    private func endSessions() {
        threads = [:]
        applyThreads()
    }

    /// A session falls asleep five minutes after its last event, and neither a long command nor a question
    /// left unanswered sends any.
    private func keepActiveSessionsAwake() {
        for (id, entry) in tracked where entry.parentId == nil && entry.activity != .finished {
            guard let session = shownSession(ofThread: id) else { continue }
            if session.task == .sleeping {
                session.updateTask(entry.activity.task)
            }
            session.resetSleepTimer()
        }
    }

    /// Matches the session's running subagents to the thread's, which a session that just came back has none of.
    private func showSubagents(of thread: T3RemoteThread, in session: SessionData) {
        let entries = tracked.values.filter { $0.parentId == thread.id }.sorted { $0.thread.id < $1.thread.id }
        for id in session.subagents.keys.sorted() where !entries.contains(where: { $0.thread.id == id }) {
            send(.subagentStop, status: Self.processingStatus, to: thread, agentId: id)
        }
        for entry in entries {
            let subagent = entry.thread
            if session.subagents[subagent.id] == nil {
                send(.subagentStarted, status: Self.processingStatus, to: thread, agentId: subagent.id)
            }
            if session.subagents[subagent.id]?.description != subagent.subagentName {
                session.linkSubagentSpawn(toolUseId: nil, agentId: subagent.id, type: nil, description: subagent.subagentName)
            }
            if session.subagents[subagent.id]?.task != entry.activity.task {
                session.updateSubagentTask(id: subagent.id, type: nil, task: entry.activity.task)
            }
        }
    }

    // MARK: - Conversations

    /// The timelines someone can see: those of the shown sessions and of the subagents in their feeds.
    private var timelinesToFollow: Set<String> {
        tracked.values.reduce(into: []) { threadIds, entry in
            guard entry.parentId == nil, let session = shownSession(ofThread: entry.thread.id) else { return }
            threadIds.insert(entry.thread.id)
            threadIds.formUnion(session.feedSubagents.map(\.id))
        }
    }

    private func updateConversation(ofThread threadId: String, _ update: (inout T3RemoteConversation) -> Void) {
        var conversation = conversations[threadId] ?? T3RemoteConversation(threadId: threadId)
        let previousPrompt = conversation.prompt
        update(&conversation)
        conversations[threadId] = conversation
        if let previousPrompt, conversation.prompt?.id != previousPrompt.id {
            // The subagents that finished under the last prompt leave the feed with it.
            shownSession(ofThread: threadId)?.clearRecentEvents()
        }
        showConversation(ofThread: threadId)
    }

    private func showConversation(ofThread threadId: String) {
        guard let conversation = conversations[threadId] else { return }
        let replies = conversation.replies.map { reply in
            AssistantMessage(
                id: reply.id,
                text: reply.text ?? "",
                timestamp: reply.startedAt.flatMap(ISO8601Timestamps.date(from:)) ?? Date()
            )
        }
        if let parentId = threads[threadId].flatMap({ parentId(ofSubagent: $0) }) {
            shownSession(ofThread: parentId)?
                .showSubagentConversation(id: threadId, prompt: conversation.prompt?.text, replies: replies)
            showOpenRequests(ofThread: parentId)
        } else {
            shownSession(ofThread: threadId)?.showConversation(
                promptId: conversation.prompt?.id,
                prompt: conversation.prompt?.text,
                replies: replies + failureReply(ofThread: threadId)
            )
            showOpenRequests(ofThread: threadId)
        }
    }

    /// A run that fails leaves no reply, only the reason on its thread.
    private func failureReply(ofThread threadId: String) -> [AssistantMessage] {
        guard let failure = threads[threadId]?.failure else { return [] }
        return [AssistantMessage(id: "failure-\(threadId)", text: failure, timestamp: Date())]
    }

    /// What the thread and its subagents need from the user, while T3 Code says they need something.
    private func showOpenRequests(ofThread threadId: String) {
        guard tracked[threadId]?.activity == .waitingForUser, let session = shownSession(ofThread: threadId) else { return }
        let waitingSubagentIds = session.activeSubagents.map(\.id).filter { tracked[$0]?.activity == .waitingForUser }
        let questions = ([threadId] + waitingSubagentIds).flatMap { id in
            (conversations[id]?.openRequests.flatMap(\.pendingQuestions) ?? [])
                + (threads[id]?.workForTheUser.map { .inT3Code($0.description) } ?? [])
        }
        guard questions != session.pendingQuestions else { return }
        session.setPendingQuestions(questions)
    }

    // MARK: - Lookup

    private func parentId(ofSubagent thread: T3RemoteThread) -> String? {
        guard thread.isSubagent else { return nil }
        return tracked.values.first { entry in
            entry.parentId == nil && shownSession(ofThread: entry.thread.id)?.feedSubagent(id: thread.id) != nil
        }?.thread.id
    }

    private func info(of thread: T3RemoteThread) -> T3RemoteThreadInfo {
        thread.info(environmentId: environmentId)
    }

    private func shownSession(ofThread threadId: String, provider: AgentProvider? = nil) -> SessionData? {
        guard let provider = provider ?? tracked[threadId]?.thread.provider,
              let session = sessionStore.session(for: ProviderSessionKey(provider: provider, rawSessionId: threadId)),
              session.t3RemoteThread != nil else { return nil }
        return session
    }
}
