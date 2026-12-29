import Foundation
import os

extension Notification.Name {
    static let sessionStoreActiveSessionCountDidChange = Notification.Name("sessionStoreActiveSessionCountDidChange")
}

@MainActor
@Observable
final class SessionStore {
    static let shared = SessionStore()

    private(set) var sessions: [ProviderSessionKey: SessionData] = [:]
    private(set) var selectedSessionKey: ProviderSessionKey?
    private(set) var selectedAt: Date?
    private var displaySessionNumbersById: [String: Int] = [:]
    private var resolveCodexMetadata: @Sendable ([String]) -> [String: CodexThreadMetadata] = { transcriptPaths in
        CodexThreadMetadataResolver.metadata(forTranscriptPaths: transcriptPaths)
    }
    private var resolveCodexCompactionSignals: @Sendable ([String]) -> [String: CodexCompactionSignal] = { threadIds in
        CodexCompactionSignalResolver.latestSignals(threadIds: threadIds)
    }
    private var codexTranscriptExists: @Sendable (String) -> Bool = { transcriptPath in
        FileManager.default.fileExists(atPath: transcriptPath)
    }
    private var resolveCodexPermissionMode: @Sendable (String) -> String? = { transcriptPath in
        CodexPermissionModeReader.shared.mode(forTranscriptAt: transcriptPath)
    }
    private var resolveGitPullRequest: @Sendable (String, String) -> GitPullRequestLookup = { branch, cwd in
        GitPullRequestResolver.shared.lookup(forBranch: branch, repositoryAt: cwd)
    }
    private var resolveHostBundleIdentifier: @MainActor (pid_t) -> String? = { processId in
        TerminalJumpService.shared.hostBundleIdentifier(hosting: processId)
    }
    private var resolveClaudeSessionName: @Sendable (Int, String, URL?) -> String? = { processId, sessionId, directory in
        ClaudeSessionNameReader.name(forProcessId: processId, sessionId: sessionId, in: directory)
    }
    private var resolveClaudeSessionNameBySessionId: @Sendable (String, URL?) -> String? = { sessionId, directory in
        ClaudeSessionNameReader.name(forSessionId: sessionId, in: directory)
    }
    private var invalidateGitPullRequestCache: @Sendable (String) -> Void = { cwd in
        GitPullRequestResolver.shared.invalidate(repositoryAt: cwd)
    }
    private var gitBranchGenerations: [ProviderSessionKey: Int] = [:]
    private var codexPermissionModeGenerations: [ProviderSessionKey: Int] = [:]
    private var claudeSessionNameGenerations: [ProviderSessionKey: Int] = [:]
    // Sessions whose name was already looked up by session id; the scan reads every registry, so it runs once.
    private var claudeSessionNamesLookedUpBySessionId: Set<ProviderSessionKey> = []
    private var noteClaudeAccountSession: @MainActor (URL?, String?) -> Void = { directory, configDir in
        ClaudeAccountStore.shared.noteSession(directory: directory, rawConfigDir: configDir)
    }
    private var recordLastUsedProvider: @MainActor (AgentProvider) -> Void = SessionStore.persistLastUsedProvider
    /// T3 Code delegations by the delegate's thread, so its session is listed under the chat that started it.
    private(set) var t3Delegations: [String: T3Delegation] = [:]
    // Threads already checked against T3 Code's database; each lookup starts a process, so it runs once.
    private var t3ThreadsLookedUp: Set<String> = []
    private var resolveT3Delegation: @Sendable (String) -> T3Delegation? = { threadId in
        T3ThreadLineageReader.delegation(ofThread: threadId)
    }
    // A delegation outlives its delegate's session so a resumed delegate is grouped again; past this many,
    // those without a session are dropped.
    static let maxT3Delegations = 128
    // T3 Code names a thread about a second after its first reply; reading again after a reply catches that.
    private static let defaultClaudeSessionNameRecheckDelay: Duration = .seconds(3)
    private var claudeSessionNameRecheckDelay = SessionStore.defaultClaudeSessionNameRecheckDelay
    private var armedPullRequestInvalidations: [ProviderSessionKey: Set<String>] = [:]
    private static let anyToolUseArm = ""
    private var gitRefreshTask: Task<Void, Never>?
    private var gitRefreshInterval: Duration = .seconds(30)
    private static let gitRefreshActivityWindow: TimeInterval = 900

    private init() {}

    var selectedSessionId: String? {
        selectedSessionKey?.stableId
    }

    var sortedSessions: [SessionData] {
        sessions.values.sorted { lhs, rhs in
            if lhs.isProcessing != rhs.isProcessing {
                return lhs.isProcessing
            }
            return lhs.lastActivity > rhs.lastActivity
        }
    }

    /// The session list's rows: `sortedSessions`, with T3 Code delegates under the chat that started them.
    var sessionListEntries: [SessionListEntry] {
        SessionListEntry.entries(sessions: sortedSessions, delegations: t3Delegations)
    }

    static let islandSessionLimit = 5

    /// T3 Code delegates of a running chat, by that chat's session id; the island shows them as minis beside it.
    var t3DelegatesByParentSession: [String: [SessionData]] {
        T3Delegation.delegatesByParentSession(sessions: Array(sessions.values), delegations: t3Delegations)
    }

    func stopIsFinalResult(of session: SessionData) -> Bool {
        T3Delegation.stopIsFinalResult(of: session, sessions: Array(sessions.values), delegations: t3Delegations)
    }

    /// The sessions that could get a full-size sprite: all but the delegates shown as minis.
    private var fullSpriteSessions: [SessionData] {
        let miniSessionIds = Set(t3DelegatesByParentSession.values.joined().map(\.id))
        return sessions.values.filter { !miniSessionIds.contains($0.id) }
    }

    /// The sessions that get a sprite on the island: the selected one, those waiting on the user, the busy ones, then the most recent.
    var islandSessions: [SessionData] {
        Self.islandSessions(
            from: fullSpriteSessions,
            selected: selectedSessionKey,
            delegatesBySession: t3DelegatesByParentSession
        )
    }

    /// How many sessions the island leaves out, for its "+N" marker.
    var hiddenIslandSessionCount: Int {
        fullSpriteSessions.count - islandSessions.count
    }

    static func islandSessions(
        from sessions: [SessionData],
        selected: ProviderSessionKey? = nil,
        delegatesBySession: [String: [SessionData]] = [:],
        limit: Int = islandSessionLimit
    ) -> [SessionData] {
        func ownRank(_ session: SessionData) -> Int {
            if session.sessionKey == selected { return 0 }
            if session.task == .waiting { return 1 }
            return session.isProcessing ? 2 : 3
        }
        // A chat's delegates are minis beside its sprite, so the chat is as relevant as the most relevant of them.
        let ranks = Dictionary(uniqueKeysWithValues: sessions.map { session in
            let group = [session] + (delegatesBySession[session.id] ?? [])
            return (session.id, group.map(ownRank).min() ?? ownRank(session))
        })
        func relevanceRank(_ session: SessionData) -> Int {
            ranks[session.id] ?? ownRank(session)
        }
        let byRelevance = sessions.sorted { lhs, rhs in
            let lhsRank = relevanceRank(lhs)
            let rhsRank = relevanceRank(rhs)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.lastActivity > rhs.lastActivity
        }
        return Array(byRelevance.prefix(limit))
    }

    var activeSessionCount: Int {
        sessions.count
    }

    var selectedSession: SessionData? {
        guard let selectedSessionKey else { return nil }
        return sessions[selectedSessionKey]
    }

    var effectiveSession: SessionData? {
        if let selected = selectedSession {
            return selected
        }
        if sessions.count == 1 {
            return sessions.values.first
        }
        return sortedSessions.first
    }

    func latestSession(for provider: AgentProvider) -> SessionData? {
        sortedSessions.first { $0.provider == provider }
    }

    func latestSession(excluding provider: AgentProvider?) -> SessionData? {
        if let pinned = pinnedSelectedSession, pinned.provider != provider {
            return pinned
        }
        return sortedSessions.first { $0.provider != provider }
    }

    private var pinnedSelectedSession: SessionData? {
        guard let selected = selectedSession else { return nil }
        let otherActivities = sessions.values
            .filter { $0.sessionKey != selected.sessionKey }
            .map(\.lastActivity)
        return Self.pinnedSession(
            selected: selected,
            selectedAt: selectedAt,
            otherSessionActivities: otherActivities
        )
    }

    static func pinnedSession(
        selected: SessionData?,
        selectedAt: Date?,
        otherSessionActivities: [Date]
    ) -> SessionData? {
        guard let selected, let selectedAt else { return nil }
        let overridden = otherSessionActivities.contains { $0 > selectedAt }
        return overridden ? nil : selected
    }

    func selectSession(_ sessionKey: ProviderSessionKey) {
        guard sessions[sessionKey] != nil else { return }
        selectedSessionKey = sessionKey
        selectedAt = Date()
    }

    @discardableResult
    func selectSession(matchingStableId stableId: String) -> SessionData? {
        guard let sessionKey = ProviderSessionKey(stableId: stableId) else { return nil }
        selectSession(sessionKey)
        return sessions[sessionKey]
    }

    func clearSelectedSession() {
        selectedSessionKey = nil
        selectedAt = nil
    }

    func process(_ event: HookEvent, sessionStartTimeOverride: Date? = nil) -> SessionData {
        let isInteractive = event.interactive ?? true
        // Remember the active provider so the next launch wave uses the last mascot.
        recordLastUsedProvider(event.provider)
        let session = getOrCreateSession(
            sessionKey: event.sessionKey,
            cwd: event.cwd,
            isInteractive: isInteractive,
            sessionStartTime: sessionStartTimeOverride
        )
        if let devinCloudSession = event.devinCloudSession {
            updateDevinCloudSession(devinCloudSession, for: event.sessionKey)
        }
        if let t3RemoteThread = event.t3RemoteThread {
            updateT3RemoteThread(t3RemoteThread, for: event.sessionKey)
        }
        let isProcessing = Self.isProcessingStatus(event.status)
        let agentId = event.agentId
        // A subagent's events say nothing about whether its parent is still working.
        if agentId == nil, event.event != .subagentStop {
            session.updateProcessingState(isProcessing: isProcessing)
        }
        if session.task == .sleeping, agentId != nil || event.event == .subagentStop {
            let awakeTask: NotchiTask = session.isProcessing ? .working : .idle
            session.updateTask(session.pendingQuestions.isEmpty ? awakeTask : .waiting)
        }

        if event.provider == .codex {
            refreshCodexPermissionMode(
                for: session,
                sessionKey: event.sessionKey,
                transcriptPath: event.transcriptPath ?? session.codexTranscriptPath
            )
        } else if agentId == nil, let mode = event.permissionMode {
            session.updatePermissionMode(mode)
        }
        let eventCommandChangesPullRequests = (event.toolInput?["command"]?.value as? String)
            .map(Self.commandLikelyChangedPullRequests) ?? false
        switch event.event {
        case .preToolUse where eventCommandChangesPullRequests:
            armedPullRequestInvalidations[event.sessionKey, default: []]
                .insert(event.toolUseId ?? Self.anyToolUseArm)
        case .postToolUse:
            var consumedArm = false
            if var armed = armedPullRequestInvalidations[event.sessionKey] {
                consumedArm = armed.remove(event.toolUseId ?? Self.anyToolUseArm) != nil
                armedPullRequestInvalidations[event.sessionKey] = armed.isEmpty ? nil : armed
            }
            if consumedArm || eventCommandChangesPullRequests {
                invalidateGitPullRequestCache(event.cwd)
            }
        default:
            break
        }
        refreshGitBranch(for: session, sessionKey: event.sessionKey, cwd: event.cwd)
        ensureGitRefreshLoop()

        let previousHostProcessId = session.hostProcessId
        session.updateClaudeRuntime(processId: event.claudeProcessId)
        session.updateClaudeAccount(configDir: event.claudeConfigDir, transcriptPath: event.transcriptPath)
        if event.provider == .claude, event.t3RemoteThread == nil {
            noteClaudeAccountSession(session.claudeConfigDirectory, session.claudeConfigDir)
        }
        session.updateCodexRuntime(processId: event.codexProcessId, origin: event.codexOrigin)
        session.updateDevinRuntime(processId: event.devinProcessId)
        session.updateT3ThreadId(event.t3ThreadId)
        session.updateRexPaneId(event.rexPaneId)
        recordT3Delegation(from: event, parent: session)
        lookUpT3DelegationIfNeeded(for: session)
        if event.claudeProcessId != nil, let processId = session.claudeProcessId {
            refreshClaudeSessionName(for: session, sessionKey: event.sessionKey, processId: processId)
        } else if event.event == .stop, let processId = session.claudeProcessId {
            refreshClaudeSessionName(
                for: session,
                sessionKey: event.sessionKey,
                processId: processId,
                after: claudeSessionNameRecheckDelay
            )
        } else if event.provider == .claude,
                  event.t3RemoteThread == nil,
                  session.claudeProcessId == nil,
                  session.claudeSessionName == nil,
                  claudeSessionNamesLookedUpBySessionId.insert(event.sessionKey).inserted {
            refreshClaudeSessionNameBySessionId(for: session, sessionKey: event.sessionKey)
        }
        if let hostProcessId = session.hostProcessId,
           hostProcessId != previousHostProcessId,
           let processId = pid_t(exactly: hostProcessId) {
            session.updateHostBundleIdentifier(resolveHostBundleIdentifier(processId))
        }
        if event.provider == .codex, let transcriptPath = event.transcriptPath {
            session.updateCodexThreadMetadata(
                transcriptPath: transcriptPath,
                metadata: nil
            )
        }

        let previousRequestId = session.pendingQuestionResponseContext?.requestId
        switch event.event {
        case .userPromptSubmitted:
            if event.userPrompt != nil || event.userPromptHasAttachments {
                session.recordUserPrompt(
                    event.userPrompt,
                    hasAttachments: event.userPromptHasAttachments,
                    imageAttachments: event.userPromptImageAttachments,
                    hasOtherAttachments: event.userPromptHasOtherAttachments
                )
            }
            // A finished subagent's notification continues the conversation: its feed stays, and so
            // does a card a still-running subagent is waiting on.
            let isTaskNotification = SessionData.isTaskNotificationPrompt(event.userPrompt)
            if !isTaskNotification {
                session.clearRecentEvents()
                session.clearAssistantMessages()
            }
            if !isTaskNotification || session.pendingQuestionLiveAgentId == nil {
                session.clearPendingQuestions()
            }
            if Self.isLocalSlashCommand(event.userPrompt) {
                session.updateTask(.idle)
            } else {
                session.advanceSpinnerVerbForReply()
                session.updateTask(session.pendingQuestions.isEmpty ? .working : .waiting)
            }

        case .preCompact:
            session.updateTask(.compacting)

        case .sessionStarted:
            if isProcessing {
                session.updateTask(.working)
            }

        case .subagentStarted:
            if let agentId {
                session.startSubagent(id: agentId, type: event.agentType)
            }

        case .preToolUse:
            let toolInput = event.toolInput?.mapValues { $0.value }
            let isQuestion = event.tool == "AskUserQuestion"
            if let agentId {
                session.updateSubagentTask(id: agentId, type: event.agentType, task: isQuestion ? .waiting : .working)
            } else if let tool = event.tool, SessionEvent.subagentSpawnTools.contains(tool) {
                session.recordSubagentSpawn(
                    toolUseId: event.toolUseId,
                    type: toolInput?["subagent_type"] as? String,
                    description: toolInput?["description"] as? String
                )
            }
            session.recordPreToolUse(tool: event.tool, toolInput: toolInput, toolUseId: event.toolUseId, agentId: agentId)
            // Codex has no reading sprite.
            if event.provider != .codex {
                if let tool = event.tool, SessionEvent.webTools.contains(tool) {
                    session.startReading(toolUseId: event.toolUseId, agentId: agentId)
                } else {
                    session.endReadingIfMovedOn(agentId: agentId)
                }
            }
            if isQuestion {
                session.updateTask(.waiting)
                session.setPendingQuestions(
                    Self.parseQuestions(from: event.toolInput),
                    responseContext: Self.buildQuestionResponseContext(for: event, kind: .askUserQuestion),
                    agentId: agentId,
                    toolUseId: event.toolUseId
                )
            } else {
                Self.settlePendingQuestion(in: session, after: event)
            }

        case .permissionRequest:
            if let agentId {
                session.updateSubagentTask(id: agentId, type: event.agentType, task: .waiting)
            }
            session.updateTask(.waiting)
            if event.tool == "AskUserQuestion" {
                session.setPendingQuestions(
                    Self.parseQuestions(from: event.toolInput),
                    responseContext: Self.buildQuestionResponseContext(for: event, kind: .askUserQuestion),
                    agentId: agentId,
                    toolUseId: event.toolUseId
                )
            } else {
                let question = Self.buildPermissionQuestion(
                    provider: event.provider,
                    tool: event.tool,
                    toolInput: event.toolInput,
                    permissionSuggestions: event.permissionSuggestions,
                    header: agentId.flatMap { session.subagents[$0]?.label }
                )
                session.setPendingQuestions(
                    [question],
                    responseContext: Self.buildQuestionResponseContext(for: event, kind: .permissionRequest),
                    agentId: agentId,
                    toolUseId: event.toolUseId
                )
            }

        case .postToolUse:
            let success = event.status != "error"
            if let agentId {
                session.updateSubagentTask(id: agentId, type: event.agentType, task: .working)
            } else if let tool = event.tool, SessionEvent.subagentSpawnTools.contains(tool), let spawnedAgentId = event.spawnedAgentId {
                let toolInput = event.toolInput?.mapValues { $0.value }
                session.linkSubagentSpawn(
                    toolUseId: event.toolUseId,
                    agentId: spawnedAgentId,
                    type: toolInput?["subagent_type"] as? String,
                    description: toolInput?["description"] as? String
                )
            }
            session.recordPostToolUse(tool: event.tool, toolUseId: event.toolUseId, success: success, agentId: agentId)
            session.finishReading(toolUseId: event.toolUseId, agentId: agentId)
            Self.settlePendingQuestion(in: session, after: event)

        case .stop:
            if let runningSubagents = event.runningSubagents {
                session.reconcileSubagents(running: runningSubagents)
            }
            session.clearSubagentSpawns()
            // A background subagent can still be waiting on its card after the parent's turn ends.
            if session.pendingQuestionLiveAgentId != nil, !session.pendingQuestions.isEmpty {
                session.updateTask(.waiting)
            } else {
                session.clearPendingQuestions()
                session.updateTask(.idle)
            }

        case .subagentStop:
            if let agentId {
                session.finishSubagent(id: agentId)
                if session.pendingQuestionAgentId == agentId, !session.pendingQuestions.isEmpty {
                    session.clearPendingQuestions()
                    session.updateTask(session.isProcessing ? .working : .idle)
                }
            }

        case .sessionEnded:
            session.endSession()
            removeSession(event.sessionKey)
        }

        // Once its card is cleared or replaced, nothing can answer that request, so free its waiting hook.
        if let previousRequestId,
           event.event == .sessionEnded || session.pendingQuestionResponseContext?.requestId != previousRequestId {
            HookInteractionResponseBroker.shared.abandonWait(requestId: previousRequestId)
        }

        return session
    }

    /// A tool event means its agent moved past any card it raised. The parent keeps waiting while
    /// another agent's card is open; otherwise its own events mean it's working.
    private static func settlePendingQuestion(in session: SessionData, after event: HookEvent) {
        // Devin reports its subagents' tool calls as the session's own, so only the call it asked about settles its card.
        if event.provider == .devin, !session.pendingQuestions.isEmpty, event.toolUseId != session.pendingQuestionToolUseId {
            return
        }
        let agentId = event.agentId
        let settledOwnCard = session.isPendingQuestion(ownedBy: agentId)
        if settledOwnCard {
            session.clearPendingQuestions()
        }
        if agentId == nil {
            session.updateTask(session.pendingQuestions.isEmpty ? .working : .waiting)
        } else if settledOwnCard {
            session.updateTask(session.isProcessing ? .working : .idle)
        }
    }

    func displaySessionNumber(for session: SessionData) -> Int {
        displaySessionNumbersById[session.id] ?? 1
    }

    private func t3DelegateTitle(of session: SessionData) -> String? {
        session.t3ThreadId.flatMap { t3Delegations[$0]?.title }
    }

    func displaySessionLabel(for session: SessionData) -> String {
        if let title = t3DelegateTitle(of: session) {
            return title
        }
        let number = displaySessionNumber(for: session)
        guard let name = session.providerSessionName else {
            return "\(session.projectName) #\(number)"
        }
        let isShared = sessions.values.contains { $0 !== session && $0.providerSessionName == name }
        return isShared ? "\(name) #\(number)" : name
    }

    func displayTitle(for session: SessionData) -> String {
        let label = displaySessionLabel(for: session)
        // A delegate's prompt is its whole brief; the title its parent gave it already says what it is.
        if t3DelegateTitle(of: session) != nil {
            return label
        }
        if let detail = session.codexTitle ?? session.lastUserPrompt {
            // T3 Code calls a thread by its prompt's first line until it has thought of a better name.
            if detail.prefix(while: { !$0.isNewline }) == session.providerSessionName ?? "" {
                return label
            }
            return "\(label) - \(detail.truncatedForPrompt())"
        }
        return label
    }

    private func getOrCreateSession(
        sessionKey: ProviderSessionKey,
        cwd: String,
        isInteractive: Bool,
        sessionStartTime: Date?
    ) -> SessionData {
        if let existing = sessions[sessionKey] {
            return existing
        }

        let existingXPositions = sessions.values.map(\.spriteXPosition)
        let session = SessionData(
            sessionKey: sessionKey,
            cwd: cwd,
            isInteractive: isInteractive,
            existingXPositions: existingXPositions,
            sessionStartTime: sessionStartTime ?? Date()
        )
        sessions[sessionKey] = session
        recomputeDisplaySessionNumbers()
        postActiveSessionCountChange()

        if activeSessionCount == 1 {
            selectedSessionKey = session.sessionKey
            selectedAt = Date()
        } else {
            selectedSessionKey = nil
            selectedAt = nil
        }

        return session
    }

    nonisolated static func commandLikelyChangedPullRequests(_ command: String) -> Bool {
        let gitPush = #"(^|[\s;&|(])git(\s+(-C\s+\S+|-\S+))*\s+push\b"#
        let ghPr = #"(^|[\s;&|(])gh\s+pr\b"#
        return command.range(of: gitPush, options: .regularExpression) != nil
            || command.range(of: ghPr, options: .regularExpression) != nil
    }

    private func ensureGitRefreshLoop() {
        guard gitRefreshTask == nil else { return }
        gitRefreshTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: gitRefreshInterval)
                guard !Task.isCancelled else { return }
                if sessions.isEmpty {
                    gitRefreshTask = nil
                    return
                }
                let activityCutoff = Date().addingTimeInterval(-Self.gitRefreshActivityWindow)
                for (sessionKey, session) in sessions where session.lastActivity > activityCutoff {
                    refreshGitBranch(for: session, sessionKey: sessionKey, cwd: session.cwd)
                }
            }
        }
    }

    private func refreshGitBranch(for session: SessionData, sessionKey: ProviderSessionKey, cwd: String) {
        // A session that runs elsewhere has no folder on this Mac; Devin or T3 Code reports its pull request.
        guard !cwd.isEmpty else { return }
        let generation = (gitBranchGenerations[sessionKey] ?? 0) + 1
        gitBranchGenerations[sessionKey] = generation
        let resolvePullRequest = resolveGitPullRequest
        Task.detached(priority: .utility) {
            let branch = GitBranchReader.branch(forRepositoryAt: cwd)
            await MainActor.run {
                guard self.sessions[sessionKey] === session,
                      self.gitBranchGenerations[sessionKey] == generation else { return }
                if session.gitBranch != branch {
                    session.updateGitPullRequest(nil)
                }
                session.updateGitBranch(branch)
            }
            let lookup = branch.map { resolvePullRequest($0, cwd) } ?? .resolved(nil)
            await MainActor.run {
                guard self.sessions[sessionKey] === session,
                      session.gitBranch == branch,
                      case .resolved(let pullRequest) = lookup else { return }
                session.updateGitPullRequest(pullRequest)
            }
        }
    }

    private func refreshClaudeSessionName(
        for session: SessionData,
        sessionKey: ProviderSessionKey,
        processId: Int,
        after delay: Duration = .zero
    ) {
        let resolve = resolveClaudeSessionName
        let sessionId = session.rawSessionId
        let configDirectory = session.claudeConfigDirectory
        applyClaudeSessionName(for: session, sessionKey: sessionKey, after: delay) {
            resolve(processId, sessionId, configDirectory)
        }
    }

    private func refreshClaudeSessionNameBySessionId(for session: SessionData, sessionKey: ProviderSessionKey) {
        let resolve = resolveClaudeSessionNameBySessionId
        let sessionId = session.rawSessionId
        let configDirectory = session.claudeConfigDirectory
        applyClaudeSessionName(for: session, sessionKey: sessionKey) {
            resolve(sessionId, configDirectory)
        }
    }

    private func applyClaudeSessionName(
        for session: SessionData,
        sessionKey: ProviderSessionKey,
        after delay: Duration = .zero,
        lookup: @escaping @Sendable () -> String?
    ) {
        let generation = (claudeSessionNameGenerations[sessionKey] ?? 0) + 1
        claudeSessionNameGenerations[sessionKey] = generation
        Task.detached(priority: .utility) {
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            let name = lookup()
            await MainActor.run {
                guard self.sessions[sessionKey] === session,
                      self.claudeSessionNameGenerations[sessionKey] == generation else { return }
                let previousName = session.claudeSessionName
                session.updateClaudeSessionName(name)
                if session.claudeSessionName != previousName {
                    self.recomputeDisplaySessionNumbers()
                }
            }
        }
    }

    private func refreshCodexPermissionMode(
        for session: SessionData,
        sessionKey: ProviderSessionKey,
        transcriptPath: String?
    ) {
        guard let transcriptPath, !transcriptPath.isEmpty else { return }
        let generation = (codexPermissionModeGenerations[sessionKey] ?? 0) + 1
        codexPermissionModeGenerations[sessionKey] = generation
        let resolve = resolveCodexPermissionMode
        Task.detached(priority: .utility) {
            guard let mode = resolve(transcriptPath) else { return }
            await MainActor.run {
                guard self.sessions[sessionKey] === session,
                      self.codexPermissionModeGenerations[sessionKey] == generation else { return }
                session.updatePermissionMode(mode)
            }
        }
    }

    private func recordT3Delegation(from event: HookEvent, parent: SessionData) {
        guard event.event == .postToolUse,
              let delegateThreadId = event.t3DelegatedThreadId,
              let parentThreadId = parent.t3ThreadId else { return }
        let title = (event.toolInput?["title"]?.value as? String).flatMap { $0.isEmpty ? nil : $0 }
        t3Delegations[delegateThreadId] = T3Delegation(
            parentThreadId: parentThreadId,
            parentName: displaySessionLabel(for: parent),
            title: title
        )
        if t3Delegations.count > Self.maxT3Delegations {
            let trackedThreadIds = Set(sessions.values.compactMap(\.t3ThreadId))
            t3Delegations = t3Delegations.filter { $0.key == delegateThreadId || trackedThreadIds.contains($0.key) }
        }
    }

    /// Covers a delegate whose parent delegated before notchi was running to see it.
    private func lookUpT3DelegationIfNeeded(for session: SessionData) {
        guard let threadId = session.t3ThreadId,
              threadId.hasPrefix(T3ThreadLineageReader.delegatedThreadPrefix),
              t3Delegations[threadId] == nil,
              t3ThreadsLookedUp.insert(threadId).inserted else { return }
        let resolve = resolveT3Delegation
        Task.detached(priority: .utility) {
            let delegation = resolve(threadId)
            await MainActor.run {
                // The parent's own hook event may have arrived meanwhile, and it names the delegate itself.
                guard let delegation, self.t3Delegations[threadId] == nil else { return }
                self.t3Delegations[threadId] = delegation
            }
        }
    }

    private func removeSession(_ sessionKey: ProviderSessionKey) {
        if let threadId = sessions[sessionKey]?.t3ThreadId {
            t3ThreadsLookedUp.remove(threadId)
        }
        sessions.removeValue(forKey: sessionKey)
        gitBranchGenerations.removeValue(forKey: sessionKey)
        codexPermissionModeGenerations.removeValue(forKey: sessionKey)
        claudeSessionNameGenerations.removeValue(forKey: sessionKey)
        claudeSessionNamesLookedUpBySessionId.remove(sessionKey)
        armedPullRequestInvalidations.removeValue(forKey: sessionKey)
        recomputeDisplaySessionNumbers()
        postActiveSessionCountChange()

        if selectedSessionKey == sessionKey {
            selectedSessionKey = nil
            selectedAt = nil
        }

        if selectedSessionKey == nil, activeSessionCount == 1 {
            selectedSessionKey = sessions.keys.first
            selectedAt = Date()
        }
    }

    func dismissSession(_ sessionKey: ProviderSessionKey) {
        if let requestId = sessions[sessionKey]?.pendingQuestionResponseContext?.requestId {
            HookInteractionResponseBroker.shared.abandonWait(requestId: requestId)
        }
        sessions[sessionKey]?.endSession()
        removeSession(sessionKey)
    }

    func codexThreadMetadataRequests() -> [CodexThreadMetadataRequest] {
        sessions.values.compactMap { session in
            guard let transcriptPath = session.codexTranscriptPath else { return nil }
            return CodexThreadMetadataRequest(
                sessionKey: session.sessionKey,
                transcriptPath: transcriptPath
            )
        }
    }

    func codexCompactionSignalRequests() -> [CodexCompactionSignalRequest] {
        sessions.values.compactMap { session in
            // Compaction only shows while a turn runs, so idle threads don't need the logs query.
            guard session.isCodexThreadBacked, session.isProcessing else { return nil }
            return CodexCompactionSignalRequest(
                sessionKey: session.sessionKey,
                threadId: session.rawSessionId
            )
        }
    }

    func resolveCodexThreadMetadata(_ requests: [CodexThreadMetadataRequest]) async -> [CodexThreadMetadataUpdate] {
        let resolver = resolveCodexMetadata
        let transcriptExists = codexTranscriptExists
        return await Task.detached(priority: .utility) {
            Self.makeCodexThreadMetadataUpdates(
                requests: requests,
                resolver: resolver,
                transcriptExists: transcriptExists
            )
        }.value
    }

    private nonisolated static func makeCodexThreadMetadataUpdates(
        requests: [CodexThreadMetadataRequest],
        resolver: @Sendable ([String]) -> [String: CodexThreadMetadata],
        transcriptExists: @Sendable (String) -> Bool
    ) -> [CodexThreadMetadataUpdate] {
        let metadataByPath = resolver(requests.map(\.transcriptPath))
        return requests.map { request in
            let metadata = metadataByPath[request.transcriptPath]
            return CodexThreadMetadataUpdate(
                sessionKey: request.sessionKey,
                transcriptPath: request.transcriptPath,
                metadata: metadata,
                transcriptExists: metadata != nil || transcriptExists(request.transcriptPath)
            )
        }
    }

    func resolveCodexCompactionSignals(_ requests: [CodexCompactionSignalRequest]) async -> [CodexCompactionSignalUpdate] {
        let resolver = resolveCodexCompactionSignals
        return await Task.detached(priority: .utility) {
            let signalsByThreadId = resolver(Array(Set(requests.map(\.threadId))))
            return requests.map { request in
                CodexCompactionSignalUpdate(
                    sessionKey: request.sessionKey,
                    signal: signalsByThreadId[request.threadId]
                )
            }
        }.value
    }

    func applyCodexThreadMetadata(_ updates: [CodexThreadMetadataUpdate]) -> [SessionData] {
        var closedSessions: [SessionData] = []

        for update in updates {
            guard let session = sessions[update.sessionKey],
                  session.codexTranscriptPath == update.transcriptPath else {
                continue
            }

            // WHY: Deleting a chat in the Codex app removes its thread row and
            // rollout file without firing a hook. Require both to be gone, and the
            // row to have been seen before, so a failed sqlite read or a thread
            // that hasn't been written yet doesn't drop a live session.
            let isDeleted = update.metadata == nil
                && session.hasResolvedCodexThread
                && !update.transcriptExists

            session.updateCodexThreadMetadata(
                transcriptPath: update.transcriptPath,
                metadata: update.metadata
            )

            if session.codexArchived || isDeleted {
                closedSessions.append(session)
            }
        }

        return closedSessions
    }

    func applyCodexCompactionSignals(_ updates: [CodexCompactionSignalUpdate]) {
        for update in updates {
            sessions[update.sessionKey]?.updateCodexCompactionSignal(update.signal)
        }
    }

    func recordAssistantMessages(_ messages: [AssistantMessage], for sessionKey: ProviderSessionKey) {
        guard let session = sessions[sessionKey] else { return }
        session.recordAssistantMessages(messages)
    }

    func updateContextTokens(_ tokens: Int, peak: Int?, for sessionKey: ProviderSessionKey) {
        sessions[sessionKey]?.updateContextTokens(tokens, peak: peak)
    }

    func updateFastMode(_ isFastMode: Bool, for sessionKey: ProviderSessionKey) {
        sessions[sessionKey]?.updateFastMode(isFastMode)
    }

    func updateDevinCloudSession(_ info: DevinCloudSessionInfo, for sessionKey: ProviderSessionKey) {
        guard let session = sessions[sessionKey], session.devinCloudSession != info else { return }
        session.updateDevinCloudSession(info)
        // Its title names it, and sessions sharing a name are numbered.
        recomputeDisplaySessionNumbers()
    }

    func updateT3RemoteThread(_ info: T3RemoteThreadInfo, for sessionKey: ProviderSessionKey) {
        guard let session = sessions[sessionKey], session.t3RemoteThread != info else { return }
        session.updateT3RemoteThread(info)
        // Its title names it, and sessions sharing a name are numbered.
        recomputeDisplaySessionNumbers()
    }

    func session(for sessionKey: ProviderSessionKey) -> SessionData? {
        sessions[sessionKey]
    }

    @discardableResult
    func answerPendingQuestions(
        in sessionKey: ProviderSessionKey,
        selectedOptionIndexesByQuestion: [Int: Int],
        customAnswersByQuestion: [Int: String] = [:]
    ) -> Bool {
        guard let session = sessions[sessionKey],
              let context = session.pendingQuestionResponseContext,
              !session.pendingQuestions.isEmpty else {
            return false
        }

        if context.kind == .permissionRequest {
            return answerPermissionRequest(
                session: session,
                context: context,
                selectedOptionIndexesByQuestion: selectedOptionIndexesByQuestion
            )
        }

        var answers: [String: String] = [:]
        for questionIndex in session.pendingQuestions.indices {
            if let customAnswer = customAnswersByQuestion[questionIndex]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !customAnswer.isEmpty {
                let question = session.pendingQuestions[questionIndex]
                answers[question.question] = customAnswer
                continue
            }

            guard let optionIndex = selectedOptionIndexesByQuestion[questionIndex] else {
                return false
            }

            let question = session.pendingQuestions[questionIndex]
            guard question.options.indices.contains(optionIndex) else { return false }

            let option = question.options[optionIndex]
            guard !PendingQuestion.isFreeTextOptionLabel(option.label) else {
                return false
            }

            answers[question.question] = option.label
        }

        guard let responseData = HookInteractionResponse.makeAskUserQuestionResponse(
            hookEventName: context.hookEventName,
            toolInput: context.toolInput,
            answers: answers
        ) else {
            return false
        }

        guard HookInteractionResponseBroker.shared.submitResponse(
            responseData,
            for: context.requestId
        ) else {
            session.resolvePendingQuestion(relayed: false)
            return false
        }

        session.resolvePendingQuestion(relayed: true)
        return true
    }

    private func answerPermissionRequest(
        session: SessionData,
        context: PendingQuestionResponseContext,
        selectedOptionIndexesByQuestion: [Int: Int]
    ) -> Bool {
        guard selectedOptionIndexesByQuestion.count == 1,
              let optionIndex = selectedOptionIndexesByQuestion[0],
              let question = session.pendingQuestions.first,
              question.options.indices.contains(optionIndex),
              let decision = PermissionRequestDecision(optionLabel: question.options[optionIndex].label),
              let responseData = HookInteractionResponse.makePermissionRequestResponse(
                decision: decision,
                hookEventName: context.hookEventName,
                toolInput: context.toolInput,
                permissionSuggestions: context.permissionSuggestions
              ) else {
            return false
        }

        guard HookInteractionResponseBroker.shared.submitResponse(
            responseData,
            for: context.requestId
        ) else {
            session.resolvePendingQuestion(relayed: false)
            return false
        }

        session.resolvePendingQuestion(relayed: true)
        return true
    }

    @discardableResult
    func cancelPendingQuestion(in sessionKey: ProviderSessionKey) -> Bool {
        // Devin and a thread on another Mac can only be answered where they run, so their card stays until they are.
        guard let session = sessions[sessionKey],
              !session.pendingQuestions.isEmpty,
              session.provider != .devin,
              session.t3RemoteThread == nil else {
            return false
        }

        // Working only when the broker actually relays the deny back to the hook;
        // otherwise Claude isn't waiting on us, so drop to idle.
        let denySubmitted: Bool
        if let context = session.pendingQuestionResponseContext,
           let responseData = Self.cancellationResponse(for: context) {
            denySubmitted = HookInteractionResponseBroker.shared.submitResponse(
                responseData,
                for: context.requestId
            )
        } else {
            denySubmitted = false
        }

        session.resolvePendingQuestion(relayed: denySubmitted)
        return true
    }

    private static func cancellationResponse(for context: PendingQuestionResponseContext) -> Data? {
        switch context.kind {
        case .askUserQuestion:
            HookInteractionResponse.makeAskUserQuestionCancellationResponse(
                hookEventName: context.hookEventName
            )
        case .permissionRequest:
            HookInteractionResponse.makePermissionRequestResponse(
                decision: .deny,
                hookEventName: context.hookEventName,
                toolInput: context.toolInput,
                permissionSuggestions: context.permissionSuggestions
            )
        }
    }

#if DEBUG
    func refreshCodexThreadMetadataForTesting() -> [SessionData] {
        let updates = Self.makeCodexThreadMetadataUpdates(
            requests: codexThreadMetadataRequests(),
            resolver: resolveCodexMetadata,
            transcriptExists: codexTranscriptExists
        )
        return applyCodexThreadMetadata(updates)
    }

    func refreshCodexCompactionSignalsForTesting() {
        let requests = codexCompactionSignalRequests()
        let signalsByThreadId = resolveCodexCompactionSignals(Array(Set(requests.map(\.threadId))))
        let updates = requests.map { request in
            CodexCompactionSignalUpdate(
                sessionKey: request.sessionKey,
                signal: signalsByThreadId[request.threadId]
            )
        }
        applyCodexCompactionSignals(updates)
    }

    func setCodexMetadataResolverForTesting(_ resolver: @escaping @Sendable (String) -> CodexThreadMetadata?) {
        resolveCodexMetadata = { transcriptPaths in
            var metadataByPath: [String: CodexThreadMetadata] = [:]
            for transcriptPath in transcriptPaths {
                metadataByPath[transcriptPath] = resolver(transcriptPath)
            }
            return metadataByPath
        }
    }

    func setCodexMetadataBatchResolverForTesting(
        _ resolver: @escaping @Sendable ([String]) -> [String: CodexThreadMetadata]
    ) {
        resolveCodexMetadata = resolver
    }

    func setCodexTranscriptExistsForTesting(_ transcriptExists: @escaping @Sendable (String) -> Bool) {
        codexTranscriptExists = transcriptExists
    }

    func setCodexCompactionSignalResolverForTesting(_ resolver: @escaping @Sendable ([String]) -> [String: CodexCompactionSignal]) {
        resolveCodexCompactionSignals = resolver
    }

    func setCodexPermissionModeResolverForTesting(_ resolver: @escaping @Sendable (String) -> String?) {
        resolveCodexPermissionMode = resolver
    }

    func setGitPullRequestResolverForTesting(_ resolver: @escaping @Sendable (String, String) -> GitPullRequestLookup) {
        resolveGitPullRequest = resolver
    }

    func setGitPullRequestCacheInvalidatorForTesting(_ invalidator: @escaping @Sendable (String) -> Void) {
        invalidateGitPullRequestCache = invalidator
    }

    func setClaudeAccountObserverForTesting(_ observer: @escaping @MainActor (URL?, String?) -> Void) {
        noteClaudeAccountSession = observer
    }

    func setT3DelegationResolverForTesting(_ resolver: @escaping @Sendable (String) -> T3Delegation?) {
        resolveT3Delegation = resolver
    }

    func setLastUsedProviderRecorderForTesting(_ recorder: @escaping @MainActor (AgentProvider) -> Void) {
        recordLastUsedProvider = recorder
    }

    func setClaudeSessionNameRecheckDelayForTesting(_ delay: Duration) {
        claudeSessionNameRecheckDelay = delay
    }

    func setClaudeSessionNameResolverForTesting(_ resolver: @escaping @Sendable (Int, String, URL?) -> String?) {
        resolveClaudeSessionName = resolver
    }

    func setClaudeSessionNameBySessionIdResolverForTesting(_ resolver: @escaping @Sendable (String, URL?) -> String?) {
        resolveClaudeSessionNameBySessionId = resolver
    }

    func setHostBundleIdentifierResolverForTesting(_ resolver: @escaping @MainActor (pid_t) -> String?) {
        resolveHostBundleIdentifier = resolver
    }

    func resetHostBundleIdentifierResolverForTesting() {
        resolveHostBundleIdentifier = { processId in
            TerminalJumpService.shared.hostBundleIdentifier(hosting: processId)
        }
    }

    func setGitRefreshIntervalForTesting(_ interval: Duration) {
        gitRefreshInterval = interval
        gitRefreshTask?.cancel()
        gitRefreshTask = nil
    }

    func resetTestingHooks() {
        gitRefreshInterval = .seconds(30)
        gitRefreshTask?.cancel()
        gitRefreshTask = nil
        resolveCodexPermissionMode = { transcriptPath in
            CodexPermissionModeReader.shared.mode(forTranscriptAt: transcriptPath)
        }
        resolveGitPullRequest = { branch, cwd in
            GitPullRequestResolver.shared.lookup(forBranch: branch, repositoryAt: cwd)
        }
        invalidateGitPullRequestCache = { cwd in
            GitPullRequestResolver.shared.invalidate(repositoryAt: cwd)
        }
        resolveCodexMetadata = { transcriptPaths in
            CodexThreadMetadataResolver.metadata(forTranscriptPaths: transcriptPaths)
        }
        resolveCodexCompactionSignals = { threadIds in
            CodexCompactionSignalResolver.latestSignals(threadIds: threadIds)
        }
        codexTranscriptExists = { transcriptPath in
            FileManager.default.fileExists(atPath: transcriptPath)
        }
        resolveClaudeSessionName = { processId, sessionId, directory in
            ClaudeSessionNameReader.name(forProcessId: processId, sessionId: sessionId, in: directory)
        }
        resolveT3Delegation = { threadId in
            T3ThreadLineageReader.delegation(ofThread: threadId)
        }
        t3Delegations = [:]
        t3ThreadsLookedUp = []
        resolveClaudeSessionNameBySessionId = { sessionId, directory in
            ClaudeSessionNameReader.name(forSessionId: sessionId, in: directory)
        }
        claudeSessionNamesLookedUpBySessionId = []
        claudeSessionNameRecheckDelay = Self.defaultClaudeSessionNameRecheckDelay
        noteClaudeAccountSession = { directory, configDir in
            ClaudeAccountStore.shared.noteSession(directory: directory, rawConfigDir: configDir)
        }
        recordLastUsedProvider = Self.persistLastUsedProvider
    }
#endif

    private static func persistLastUsedProvider(_ provider: AgentProvider) {
        if AppSettings.lastUsedAgentProvider != provider {
            AppSettings.lastUsedAgentProvider = provider
        }
    }

    private func postActiveSessionCountChange() {
        NotificationCenter.default.post(
            name: .sessionStoreActiveSessionCountDidChange,
            object: self
        )
    }

    private func recomputeDisplaySessionNumbers() {
        let groupedSessions = Dictionary(grouping: sessions.values) { session in
            session.providerSessionName.map { "name:\($0)" } ?? "project:\(session.projectName)"
        }
        var displayNumbers: [String: Int] = [:]

        for projectSessions in groupedSessions.values {
            let orderedSessions = projectSessions.sorted { lhs, rhs in
                if lhs.sessionStartTime != rhs.sessionStartTime {
                    return lhs.sessionStartTime < rhs.sessionStartTime
                }
                return lhs.id < rhs.id
            }

            for (index, session) in orderedSessions.enumerated() {
                displayNumbers[session.id] = index + 1
            }
        }

        displaySessionNumbersById = displayNumbers
    }

    private static func parseQuestions(from toolInput: [String: AnyCodable]?) -> [PendingQuestion] {
        guard let input = toolInput?.mapValues({ $0.value }),
              let questions = input["questions"] as? [[String: Any]] else { return [] }

        return questions.compactMap { q in
            guard let questionText = q["question"] as? String else { return nil }
            let header = q["header"] as? String
            let rawOptions = q["options"] as? [[String: Any]] ?? []
            let options = rawOptions.compactMap { opt -> (label: String, description: String?)? in
                guard let label = opt["label"] as? String else { return nil }
                return (label: label, description: opt["description"] as? String)
            }
            return PendingQuestion(
                question: questionText,
                header: header,
                options: Self.optionsWithFreeTextChoice(options)
            )
        }
    }

    private static func optionsWithFreeTextChoice(
        _ options: [(label: String, description: String?)]
    ) -> [(label: String, description: String?)] {
        let regularOptions = options.filter { !PendingQuestion.isFreeTextOptionLabel($0.label) }
        return regularOptions + [(label: PendingQuestion.freeTextOptionLabel, description: nil)]
    }

    private static func buildQuestionResponseContext(
        for event: HookEvent,
        kind: PendingQuestionResponseContext.Kind
    ) -> PendingQuestionResponseContext? {
        guard event.provider == .claude,
              let requestId = event.interactionRequestId else {
            return nil
        }

        return PendingQuestionResponseContext(
            requestId: requestId,
            hookEventName: event.event.rawValue,
            toolInput: event.toolInput,
            permissionSuggestions: event.permissionSuggestions,
            kind: kind
        )
    }

    private static let localSlashCommands: Set<String> = [
        "/clear", "/help", "/cost", "/status",
        "/vim", "/fast", "/model", "/login", "/logout",
    ]

    static func isLocalSlashCommand(_ prompt: String?) -> Bool {
        guard let prompt, prompt.hasPrefix("/") else { return false }
        let command = String(prompt.prefix(while: { !$0.isWhitespace }))
        return localSlashCommands.contains(command)
    }

    private static func buildPermissionQuestion(
        provider: AgentProvider,
        tool: String?,
        toolInput: [String: AnyCodable]?,
        permissionSuggestions: [AnyCodable]?,
        header: String? = nil
    ) -> PendingQuestion {
        let toolName = tool ?? String(localized: "Tool", comment: "Stands in for the tool's name in a permission request that doesn't give one.")
        let input = toolInput?.mapValues { $0.value }
        let description = Self.permissionQuestionText(provider: provider, tool: tool, toolInput: input)
        var options: [(label: String, description: String?)] = [
            (label: PermissionRequestDecision.allowOnceLabel, description: nil),
        ]
        if HookInteractionResponse.hasRememberablePermissionSuggestion(permissionSuggestions) {
            options.append((label: PermissionRequestDecision.allowAndRememberLabel, description: nil))
        }
        options.append((label: PermissionRequestDecision.denyLabel, description: nil))

        return PendingQuestion(
            question: description ?? String(localized: "\(toolName) wants to proceed", comment: "A permission request for a tool call; the argument is the tool's name."),
            header: header ?? String(localized: "Permission Request"),
            options: options
        )
    }

    private static func permissionQuestionText(
        provider: AgentProvider,
        tool: String?,
        toolInput: [String: Any]?
    ) -> String? {
        if provider == .codex,
           let justification = toolInput?["justification"] as? String,
           !justification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return justification
        }

        return SessionEvent.deriveDescription(tool: tool, toolInput: toolInput)
    }

    private static func isProcessingStatus(_ status: String) -> Bool {
        status != "waiting_for_input" && status != "ended"
    }
}

nonisolated struct CodexThreadMetadata: Sendable, Equatable {
    let title: String?
    let archived: Bool
}

nonisolated struct CodexThreadMetadataRequest: Sendable, Equatable {
    let sessionKey: ProviderSessionKey
    let transcriptPath: String
}

nonisolated struct CodexThreadMetadataUpdate: Sendable, Equatable {
    let sessionKey: ProviderSessionKey
    let transcriptPath: String
    let metadata: CodexThreadMetadata?
    let transcriptExists: Bool
}

nonisolated struct CodexCompactionSignal: Sendable, Equatable {
    let observedAt: Date
    let totalUsageTokens: Int
    let estimatedTokenCount: Int?
    let autoCompactLimit: Int
    let tokenLimitReached: Bool
}

nonisolated struct CodexCompactionSignalRequest: Sendable, Equatable {
    let sessionKey: ProviderSessionKey
    let threadId: String
}

nonisolated struct CodexCompactionSignalUpdate: Sendable, Equatable {
    let sessionKey: ProviderSessionKey
    let signal: CodexCompactionSignal?
}

nonisolated final class CodexSQLiteURLCache: Sendable {
    private struct Entry {
        let url: URL
        let cachedAt: Date
    }

    static let shared = CodexSQLiteURLCache(
        ttl: 60,
        list: { CodexFileSystem.scanLatestSQLiteURL(prefix: $0) },
        fileExists: { FileManager.default.fileExists(atPath: $0.path) },
        now: { Date() }
    )

    private let ttl: TimeInterval
    private let list: @Sendable (String) -> URL?
    private let fileExists: @Sendable (URL) -> Bool
    private let now: @Sendable () -> Date
    private let entries = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])

    init(
        ttl: TimeInterval,
        list: @escaping @Sendable (String) -> URL?,
        fileExists: @escaping @Sendable (URL) -> Bool,
        now: @escaping @Sendable () -> Date
    ) {
        self.ttl = ttl
        self.list = list
        self.fileExists = fileExists
        self.now = now
    }

    func url(prefix: String) -> URL? {
        let currentTime = now()
        if let entry = entries.withLock({ $0[prefix] }),
           currentTime.timeIntervalSince(entry.cachedAt) < ttl,
           fileExists(entry.url) {
            return entry.url
        }

        let resolved = list(prefix)
        entries.withLock { state in
            state[prefix] = resolved.map { Entry(url: $0, cachedAt: currentTime) }
        }
        return resolved
    }
}

nonisolated enum CodexFileSystem {
    static let sqliteSeparator = "\u{1F}"

    private static var codexDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
    }

    static func latestSQLiteURL(prefix: String) -> URL? {
        CodexSQLiteURLCache.shared.url(prefix: prefix)
    }

    static func scanLatestSQLiteURL(prefix: String) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: codexDirectoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }

        return entries.compactMap { url -> (version: Int, url: URL)? in
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix(prefix),
                  url.pathExtension == "sqlite",
                  let version = Int(name.dropFirst(prefix.count)) else {
                return nil
            }
            return (version, url)
        }
        .max { lhs, rhs in lhs.version < rhs.version }?
        .url
    }

    static func runSQLite(query: String, databasePath: String, readOnly: Bool = false) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = (readOnly ? ["-readonly"] : [])
            + ["-batch", "-noheader", "-separator", sqliteSeparator, databasePath, query]

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        // Drain stdout before waiting so sqlite3 cannot block on a full pipe
        // while Notchi waits for the process to exit.
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            return nil
        }

        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return output?.isEmpty == false ? output : nil
    }
}

nonisolated enum HookInteractionRequest {
    static let responseWaitTimeout: TimeInterval = 300

    // PermissionRequest events lack a tool_use_id, so this method may generate
    // a fresh fallback id. Store the result on HookEvent instead of
    // recomputing it later.
    static func id(for envelope: AgentHookEnvelope) -> String? {
        guard envelope.provider == .claude,
              let event = NormalizedAgentEvent.claudeEvent(named: envelope.event) else {
            return nil
        }

        let toolUseId: String
        switch event {
        case .permissionRequest:
            toolUseId = envelope.toolUseId ?? UUID().uuidString
        default:
            return nil
        }

        return id(
            provider: envelope.provider,
            rawSessionId: envelope.sessionId,
            hookEventName: envelope.event,
            toolUseId: toolUseId
        )
    }

    static func id(
        provider: AgentProvider,
        rawSessionId: String,
        hookEventName: String,
        toolUseId: String
    ) -> String {
        [
            provider.rawValue,
            rawSessionId,
            hookEventName,
            toolUseId,
        ].joined(separator: ":")
    }
}

nonisolated final class HookInteractionResponseBroker: @unchecked Sendable {
    static let shared = HookInteractionResponseBroker()

    private let condition = NSCondition()
    private var pendingRequestIds: Set<String> = []
    private var responsesByRequestId: [String: Data] = [:]
    private var abandonedRequestIds: Set<String> = []

    /// Call before the event reaches the main actor, so an abandon that beats the waiter isn't dropped.
    func registerRequest(_ requestId: String) {
        condition.lock()
        defer { condition.unlock() }
        pendingRequestIds.insert(requestId)
    }

    func waitForResponse(requestId: String, timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)

        condition.lock()
        pendingRequestIds.insert(requestId)
        defer {
            pendingRequestIds.remove(requestId)
            responsesByRequestId.removeValue(forKey: requestId)
            abandonedRequestIds.remove(requestId)
            condition.unlock()
        }

        while responsesByRequestId[requestId] == nil, !abandonedRequestIds.contains(requestId), Date() < deadline {
            condition.wait(until: deadline)
        }

        return responsesByRequestId[requestId]
    }

    /// Stops waiting on a request the agent resolved without notchi. An answer already submitted still
    /// wins, because the waiter returns a stored response before it checks for an abandon.
    func abandonWait(requestId: String) {
        condition.lock()
        defer { condition.unlock() }

        guard pendingRequestIds.contains(requestId) else { return }
        abandonedRequestIds.insert(requestId)
        condition.broadcast()
    }

    @discardableResult
    func submitResponse(_ response: Data, for requestId: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }

        guard pendingRequestIds.contains(requestId), !abandonedRequestIds.contains(requestId) else { return false }
        responsesByRequestId[requestId] = response
        condition.broadcast()
        return true
    }

#if DEBUG
    func isWaitingForResponse(requestId: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return pendingRequestIds.contains(requestId)
    }
#endif
}

nonisolated enum PermissionRequestDecision {
    // Answers are matched by label, which works localized because the card stores these same values.
    static let allowOnceLabel = String(localized: "Yes", comment: "Allows a tool call once.")
    static let allowAndRememberLabel = String(localized: "Yes, and don't ask again", comment: "Allows a tool call and remembers the choice.")
    static let denyLabel = String(localized: "No", comment: "Denies a tool call.")

    case allowOnce
    case allowAndRemember
    case deny

    init?(optionLabel: String) {
        switch optionLabel {
        case Self.allowOnceLabel:
            self = .allowOnce
        case Self.allowAndRememberLabel:
            self = .allowAndRemember
        case Self.denyLabel:
            self = .deny
        default:
            return nil
        }
    }
}

nonisolated enum HookInteractionResponse {
    private static let userCanceledQuestionReason = "Question canceled by user."

    static func makeAskUserQuestionResponse(
        hookEventName: String,
        toolInput: [String: AnyCodable]?,
        answers: [String: String]
    ) -> Data? {
        var updatedInput = recursivelyUnwrapped(toolInput) as? [String: Any] ?? [:]
        var updatedAnswers = updatedInput["answers"] as? [String: Any] ?? [:]
        for (question, answer) in answers {
            updatedAnswers[question] = answer
        }
        updatedInput["answers"] = updatedAnswers

        let output: [String: Any]
        if hookEventName == NormalizedAgentEvent.permissionRequest.rawValue {
            // Claude versions observed in the wild can surface AskUserQuestion
            // through PermissionRequest; keep the matching response shape.
            output = [
                "hookSpecificOutput": [
                    "hookEventName": hookEventName,
                    "decision": [
                        "behavior": "allow",
                        "updatedInput": updatedInput,
                    ],
                ],
            ]
        } else {
            output = [
                "hookSpecificOutput": [
                    "hookEventName": hookEventName,
                    "permissionDecision": "allow",
                    "updatedInput": updatedInput,
                ],
            ]
        }

        return try? JSONSerialization.data(withJSONObject: output)
    }

    static func makeAskUserQuestionCancellationResponse(hookEventName: String) -> Data? {
        let output: [String: Any]
        if hookEventName == NormalizedAgentEvent.permissionRequest.rawValue {
            // PermissionRequest has a distinct deny shape from PreToolUse.
            output = [
                "hookSpecificOutput": [
                    "hookEventName": hookEventName,
                    "decision": [
                        "behavior": "deny",
                        "message": userCanceledQuestionReason,
                        "interrupt": false,
                    ],
                ],
            ]
        } else {
            output = [
                "hookSpecificOutput": [
                    "hookEventName": hookEventName,
                    "permissionDecision": "deny",
                    "permissionDecisionReason": userCanceledQuestionReason,
                ],
            ]
        }

        return try? JSONSerialization.data(withJSONObject: output)
    }

    static func makePermissionRequestResponse(
        decision: PermissionRequestDecision,
        hookEventName: String,
        toolInput: [String: AnyCodable]?,
        permissionSuggestions: [AnyCodable]?
    ) -> Data? {
        let hookDecision: [String: Any]
        switch decision {
        case .allowOnce:
            hookDecision = [
                "behavior": "allow",
                "updatedInput": recursivelyUnwrapped(toolInput) as? [String: Any] ?? [:],
            ]
        case .allowAndRemember:
            guard let permissionUpdate = preferredPermissionUpdate(from: permissionSuggestions) else {
                return nil
            }
            hookDecision = [
                "behavior": "allow",
                "updatedInput": recursivelyUnwrapped(toolInput) as? [String: Any] ?? [:],
                "updatedPermissions": [permissionUpdate],
            ]
        case .deny:
            hookDecision = [
                "behavior": "deny",
                "message": "User denied this action.",
                "interrupt": false,
            ]
        }

        let output: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": hookEventName,
                "decision": hookDecision,
            ],
        ]

        return try? JSONSerialization.data(withJSONObject: output)
    }

    static func hasRememberablePermissionSuggestion(_ suggestions: [AnyCodable]?) -> Bool {
        preferredPermissionUpdate(from: suggestions) != nil
    }

    private static func preferredPermissionUpdate(from suggestions: [AnyCodable]?) -> [String: Any]? {
        guard let suggestions = recursivelyUnwrapped(suggestions) as? [[String: Any]] else { return nil }

        return suggestions.first { suggestion in
            suggestion["behavior"] as? String == "allow"
                && suggestion["destination"] as? String == "localSettings"
        } ?? suggestions.first { suggestion in
            suggestion["behavior"] as? String == "allow"
        }
    }

    private static func recursivelyUnwrapped(_ value: Any?) -> Any {
        switch value {
        case nil:
            return NSNull()
        case let value as AnyCodable:
            return recursivelyUnwrapped(value.value)
        case let dict as [String: AnyCodable]:
            return dict.mapValues { recursivelyUnwrapped($0) }
        case let dict as [String: Any]:
            return dict.mapValues { recursivelyUnwrapped($0) }
        case let array as [AnyCodable]:
            return array.map { recursivelyUnwrapped($0) }
        case let array as [Any]:
            return array.map { recursivelyUnwrapped($0) }
        default:
            return value ?? NSNull()
        }
    }
}

nonisolated enum CodexThreadMetadataResolver {
    private static var stateURL: URL? {
        CodexFileSystem.latestSQLiteURL(prefix: "state_")
    }

    // WHY: One sqlite3 spawn resolves every tracked session; the monitor loop
    // calls this on a 5s cadence, so per-session spawns multiply quickly.
    static func metadata(forTranscriptPaths transcriptPaths: [String]) -> [String: CodexThreadMetadata] {
        let requestedPaths = transcriptPaths.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !requestedPaths.isEmpty,
              let stateURL,
              FileManager.default.fileExists(atPath: stateURL.path) else {
            return [:]
        }

        let query = threadsQuery(matchingTranscriptPaths: requestedPaths)
        guard let output = CodexFileSystem.runSQLite(query: query, databasePath: stateURL.path) else {
            return [:]
        }

        return metadata(fromSQLiteOutput: output, matchingTranscriptPaths: requestedPaths)
    }

    static func metadata(
        fromSQLiteOutput output: String,
        matchingTranscriptPaths transcriptPaths: [String]
    ) -> [String: CodexThreadMetadata] {
        var metadataByPath: [String: CodexThreadMetadata] = [:]
        for transcriptPath in transcriptPaths {
            let trimmedPath = transcriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPath.isEmpty else { continue }
            metadataByPath[transcriptPath] = metadata(
                fromSQLiteOutput: output,
                matchingTranscriptPath: trimmedPath
            )
        }
        return metadataByPath
    }

    // WHY: Dumping every thread row makes the periodic monitor loop re-parse the
    // whole table; filtering in SQLite keeps the output to the tracked sessions'
    // row(s) while still resolving every session in one sqlite invocation.
    static func threadsQuery(matchingTranscriptPaths transcriptPaths: [String]) -> String {
        let trimmedPaths = transcriptPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let rolloutLiterals = trimmedPaths.map { "'\(sqlEscaped($0))'" }
        let threadIdLiterals = trimmedPaths.compactMap(codexThreadId).map { "'\(sqlEscaped($0))'" }

        var conditions = ["rollout_path IN (\(rolloutLiterals.joined(separator: ", ")))"]
        if !threadIdLiterals.isEmpty {
            conditions.append("id IN (\(threadIdLiterals.joined(separator: ", ")))")
        }

        return "SELECT id, rollout_path, hex(title), archived FROM threads " +
            "WHERE \(conditions.joined(separator: " OR "));"
    }

    private static func sqlEscaped(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    static func metadata(fromSQLiteOutput output: String, matchingTranscriptPath transcriptPath: String) -> CodexThreadMetadata? {
        let threadId = codexThreadId(from: transcriptPath)

        for row in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let parts = row.split(separator: Character(CodexFileSystem.sqliteSeparator), omittingEmptySubsequences: false)
            guard parts.count >= 4 else { continue }

            let rowId = String(parts[0])
            let rolloutPath = String(parts[1])
            let matchesThreadId = threadId.map { $0 == rowId } ?? false
            guard rolloutPath == transcriptPath || matchesThreadId else { continue }

            let title = decodeHexString(String(parts[2]))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let archived = String(parts[3]).trimmingCharacters(in: .whitespacesAndNewlines) != "0"

            return CodexThreadMetadata(
                title: title?.isEmpty == false ? title : nil,
                archived: archived
            )
        }

        return nil
    }

    private static func codexThreadId(from transcriptPath: String) -> String? {
        let fileName = URL(fileURLWithPath: transcriptPath).deletingPathExtension().lastPathComponent
        let components = fileName.split(separator: "-")
        guard components.count >= 5 else { return nil }

        let idComponents = components.suffix(5)
        let id = idComponents.joined(separator: "-")
        return id.count == 36 ? id : nil
    }

    private static func decodeHexString(_ hexString: String) -> String? {
        guard !hexString.isEmpty, hexString.count.isMultiple(of: 2) else { return nil }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(hexString.count / 2)

        var index = hexString.startIndex
        while index < hexString.endIndex {
            let nextIndex = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<nextIndex], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index = nextIndex
        }

        return String(bytes: bytes, encoding: .utf8)
    }
}

// WHY: Codex does not currently emit a documented compaction hook, and the
// rollout JSONL exposes token counts but not a stable "compacting" state. Until
// there is a public event, use Codex's local token-usage log as a best-effort
// internal signal and fail closed if its shape changes.
nonisolated enum CodexCompactionSignalResolver {
    private static var logsURL: URL? {
        CodexFileSystem.latestSQLiteURL(prefix: "logs_")
    }

    static func latestSignals(threadIds: [String]) -> [String: CodexCompactionSignal] {
        let validThreadIds = Array(Set(threadIds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }))
            .filter { UUID(uuidString: $0) != nil }

        guard !validThreadIds.isEmpty,
              let logsURL,
              FileManager.default.fileExists(atPath: logsURL.path) else {
            return [:]
        }

        let threadIdList = validThreadIds
            .map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" }
            .joined(separator: ", ")
        let query = """
        SELECT thread_id, ts, ts_nanos, feedback_log_body
        FROM (
            SELECT thread_id, ts, ts_nanos, feedback_log_body,
                   ROW_NUMBER() OVER (
                       PARTITION BY thread_id
                       ORDER BY ts DESC, ts_nanos DESC, id DESC
                   ) AS row_number
            FROM logs
            WHERE thread_id IN (\(threadIdList))
              AND target = 'codex_core::session::turn'
              AND feedback_log_body LIKE '%post sampling token usage%'
        )
        WHERE row_number = 1;
        """

        guard let output = CodexFileSystem.runSQLite(query: query, databasePath: logsURL.path) else {
            return [:]
        }

        return latestSignals(fromSQLiteOutput: output)
    }

    static func latestSignals(fromSQLiteOutput output: String) -> [String: CodexCompactionSignal] {
        var signals: [String: CodexCompactionSignal] = [:]

        for row in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = row.split(separator: Character(CodexFileSystem.sqliteSeparator), maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4,
                  UUID(uuidString: String(parts[0])) != nil,
                  let seconds = TimeInterval(String(parts[1])),
                  let nanoseconds = TimeInterval(String(parts[2])),
                  let signal = parseLogBody(
                    String(parts[3]),
                    observedAt: Date(timeIntervalSince1970: seconds + (nanoseconds / 1_000_000_000))
                  ) else {
                continue
            }

            signals[String(parts[0])] = signal
        }

        return signals
    }

    private static func parseLogBody(_ body: String, observedAt: Date) -> CodexCompactionSignal? {
        guard let totalUsageTokens = intValue(named: "total_usage_tokens", in: body),
              let autoCompactLimit = intValue(named: "auto_compact_limit", in: body),
              let tokenLimitReached = boolValue(named: "token_limit_reached", in: body) else {
            return nil
        }

        return CodexCompactionSignal(
            observedAt: observedAt,
            totalUsageTokens: totalUsageTokens,
            estimatedTokenCount: optionalIntValue(named: "estimated_token_count", in: body),
            autoCompactLimit: autoCompactLimit,
            tokenLimitReached: tokenLimitReached
        )
    }

    private static func intValue(named name: String, in text: String) -> Int? {
        guard let range = text.range(
            of: "\\b\(name)=([0-9]+)",
            options: .regularExpression
        ) else {
            return nil
        }

        let value = text[range].dropFirst(name.count + 1)
        return Int(value)
    }

    private static func optionalIntValue(named name: String, in text: String) -> Int? {
        guard let range = text.range(
            of: "\\b\(name)=Some\\(([0-9]+)\\)",
            options: .regularExpression
        ) else {
            return nil
        }

        let matched = text[range]
        let prefix = "\(name)=Some("
        return Int(matched.dropFirst(prefix.count).dropLast())
    }

    private static func boolValue(named name: String, in text: String) -> Bool? {
        guard let range = text.range(
            of: "\\b\(name)=(true|false)",
            options: .regularExpression
        ) else {
            return nil
        }

        return text[range].hasSuffix("true")
    }

}
