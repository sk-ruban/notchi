import Foundation
import Darwin
import os.log

private let logger = Logger(subsystem: "com.ruban.notchi", category: "StateMachine")

@MainActor
@Observable
final class NotchiStateMachine {
    static let shared = NotchiStateMachine()

    let sessionStore = SessionStore.shared

    private var emotionDecayTimer: Task<Void, Never>?
    private var sleepRetirementTimer: Task<Void, Never>?
    private var emotionDecayInterval = EmotionState.decayInterval
    private var pendingSyncTasks: [ProviderSessionKey: Task<Void, Never>] = [:]
    private var pendingPositionMarks: [ProviderSessionKey: Task<Void, Never>] = [:]
    private var pendingSessionStartTimes: [ProviderSessionKey: Date] = [:]
    private var emotionAnalysisTasks: [ProviderSessionKey: Task<Void, Never>] = [:]
    private var processMonitorTask: Task<Void, Never>?
    private var codexThreadMetadataMonitorTask: Task<Void, Never>?
    private var codexThreadMetadataMonitorInterval: Duration?
    private var codexThreadMetadataRefreshTask: Task<Void, Never>?
    private var codexCompactionSignalRefreshTask: Task<Void, Never>?
    private var codexCompactionSignalRefreshGeneration = 0
    private var lastCodexCompactionSignalRefreshAt: ContinuousClock.Instant?
    private var codexThreadMetadataImmediateRefreshKeys: Set<ProviderSessionKey> = []
    private var codexThreadMetadataAutoRefreshEnabled = true
    private var processMissCounts: [ProviderSessionKey: Int] = [:]
    private var fileWatchers: [ProviderSessionKey: (source: DispatchSourceFileSystemObject, fd: Int32)] = [:]
    private struct FollowedCodexSubagent {
        let parentKey: ProviderSessionKey
        let name: String?
        let transcriptPath: String
        var isRunning = true
    }

    /// Codex subagents whose transcripts are followed, by the subagent's own thread.
    private var followedCodexSubagents: [ProviderSessionKey: FollowedCodexSubagent] = [:]
    var handleClaudeUsageResumeTrigger: (ClaudeUsageResumeTrigger) -> Void = { trigger in
        ClaudeUsageServices.shared.handleClaudeResumeTrigger(trigger)
    }
    var isProcessAlive: (Int) -> Bool
    var sleepRetirementAge: () -> TimeInterval? = NotchiStateMachine.defaultSleepRetirementAge
    var analyzeEmotion: @MainActor (String) async -> (emotion: String, intensity: Double)? = { prompt in
        await EmotionAnalyzer.shared.analyze(prompt)
    }
    var readDevinSubagents: @Sendable (String, Date) -> [DevinSubagent] = {
        DevinSubagentReader.subagents(ofSession: $0, activeSince: $1)
    }
    var devinSubagentCheckInterval = NotchiStateMachine.defaultDevinSubagentCheckInterval
    var readDevinWaitEnding: @Sendable (DevinWait, Date) -> DevinWaitEnding? = {
        DevinWaitReader.ending(of: $0, lastCheck: $1)
    }
    var devinWaitCheckInterval = NotchiStateMachine.defaultDevinWaitCheckInterval
    private var devinWaitTasks: [ProviderSessionKey: Task<Void, Never>] = [:]

    private struct FollowedDevinSession {
        let startedAt = Date()
        /// Checks in a row that found nothing new.
        var quietChecks = 0
        var finishedIds: Set<String> = []
        /// Names the session itself can lose: on Stop, or by being dismissed.
        var spawnsById: [String: SubagentSpawn] = [:]
        var task: Task<Void, Never>?
    }

    private var followedDevinSessions: [ProviderSessionKey: FollowedDevinSession] = [:]
    var onCodexSessionsEnded: () -> Void = {
        Task { await CodexUsageService.shared.refreshFromAPI() }
    }

    private static let syncDebounce: Duration = .milliseconds(100)
    private static let defaultDevinSubagentCheckInterval: Duration = .seconds(1)
    private static let defaultDevinWaitCheckInterval: Duration = .seconds(2)
    /// A subagent takes a moment to reach Devin's database after it's asked for.
    private static let maxQuietDevinChecksWithNoneRunning = 5
    /// A subagent's next tool call or its end comes with a hook event, which starts the checks again.
    private static let maxQuietDevinChecksWhileRunning = 60
    private static let codexSubagentLookupAttempts = 10
    private static let codexSubagentLookupInterval: Duration = .milliseconds(250)
    private static let waitingClearGuard: TimeInterval = 2.0
    private static let processMonitorInterval: Duration = .seconds(2)
    private static let codexThreadMetadataActiveMonitorInterval: Duration = .seconds(5)
    // Each poll spawns sqlite3; archive, delete and title changes on idle threads can wait longer.
    private static let codexThreadMetadataIdleMonitorInterval: Duration = .seconds(45)
    private nonisolated static let codexCompactionSignalRefreshDebounce: Duration = .milliseconds(150)
    private nonisolated static let codexCompactionSignalMinRefreshInterval: Duration = .seconds(2)
    private static let processMissLimit = 2
    private static let sleepRetirementCheckInterval: Duration = .seconds(60)
    private static let defaultSleepRetirementAge: () -> TimeInterval? = {
        AppSettings.sleepRetirement.duration
    }
    private static let pendingSessionStartMaxAge: TimeInterval = 10 * 60

    private init() {
        isProcessAlive = Self.defaultProcessAlive
    }

    func handleEvent(_ event: HookEvent) {
        trimPendingSessionStartTimes()
        startSleepRetirementTimerIfNeeded()

        // A thread on another Mac keeps its transcript there.
        let transcriptPath = event.t3RemoteThread != nil ? nil : ConversationParser.resolvedTranscriptPath(
            for: event.provider,
            sessionId: event.rawSessionId,
            cwd: event.cwd,
            transcriptPath: event.transcriptPath
        )
        let isDone = event.status == "waiting_for_input"

        // WHY: SessionStart fires before there is any user-visible content for a
        // brand new chat. Track it immediately, but don't surface a blank session
        // until later events give us real prompt/reply/tool content.
        if event.event == .sessionStarted,
           sessionStore.session(for: event.sessionKey) == nil {
            pendingSessionStartTimes[event.sessionKey] = Date()

            switch event.provider {
            case .codex:
                refreshCodexSessionStartTracking(
                    sessionKey: event.sessionKey,
                    transcriptPath: transcriptPath,
                    isInteractive: event.interactive ?? true
                )
            default:
                if event.provider.capabilities.supportsUsageResumeTriggers {
                    handleClaudeUsageResumeTrigger(.sessionStart)
                }
            }

            return
        }

        let sessionStartTimeOverride = pendingSessionStartTimeOverride(for: event)
        let isNewSession = sessionStore.session(for: event.sessionKey) == nil
        let session = sessionStore.process(event, sessionStartTimeOverride: sessionStartTimeOverride)
        // A session that first appears mid-turn (revived after a dismissal, or seen after launch)
        // has no prompt event to start its transcript watcher.
        if isNewSession, session.isInteractive, let transcriptPath,
           ![.userPromptSubmitted, .stop, .sessionEnded].contains(event.event) {
            startFileWatcher(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
        }
        if isNewSession {
            resumeFollowingCodexSubagents(of: event.sessionKey)
        }
        if let followed = followedDevinSessions[event.sessionKey], followed.task == nil {
            followDevinSubagents(of: event.sessionKey)
        }
        if session.task != .waiting {
            devinWaitTasks.removeValue(forKey: event.sessionKey)?.cancel()
        } else if event.provider == .devin {
            followDevinWait(startedBy: event, in: session)
        }
        refreshProcessMonitoring()
        refreshCodexThreadMetadataMonitoring()
        scheduleInitialCodexThreadMetadataRefreshIfNeeded(for: event)

        if event.event != .sessionEnded, session.codexArchived {
            endClosedCodexSessions([session])
            return
        }

        switch event.event {
        case .userPromptSubmitted:
            if let transcriptPath {
                pendingPositionMarks[event.sessionKey] = Task {
                    let marked = await ConversationParser.shared.markCurrentPosition(
                        sessionKey: event.sessionKey,
                        transcriptPath: transcriptPath
                    )
                    applyReplyUsage(marked, for: event.sessionKey)
                }
            } else {
                pendingPositionMarks.removeValue(forKey: event.sessionKey)?.cancel()
            }

            if session.isInteractive, let transcriptPath {
                startFileWatcher(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
            }

            // A new turn retires the previous prompt's mood, even when this prompt isn't analyzed.
            emotionAnalysisTasks.removeValue(forKey: event.sessionKey)?.cancel()
            if session.isInteractive,
               event.provider.capabilities.supportsPromptEmotionAnalysis,
               let prompt = event.userPrompt,
               !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !SessionStore.isLocalSlashCommand(prompt) {
                analyzeEmotion(of: prompt, for: session)
            }

            // Claude Code refreshes its own Mac's login, not this one's, so a thread elsewhere resumes nothing.
            if session.isInteractive,
               event.t3RemoteThread == nil,
               event.provider.capabilities.supportsUsageResumeTriggers,
               !SessionStore.isLocalSlashCommand(event.userPrompt) {
                handleClaudeUsageResumeTrigger(.userPromptSubmit)
            }

        case .preToolUse:
            if event.provider == .devin, let tool = event.tool, SessionEvent.subagentSpawnTools.contains(tool) {
                followDevinSubagents(of: event.sessionKey)
            }
            if isDone {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }

        case .permissionRequest:
            if event.provider.capabilities.supportsPermissionPrompts {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }

        case .postToolUse:
            if event.provider == .devin, let agentId = event.spawnedAgentId {
                followDevinSubagents(of: event.sessionKey)
                followedDevinSessions[event.sessionKey]?.spawnsById[agentId] = SubagentSpawn(
                    toolUseId: event.toolUseId,
                    type: nil,
                    description: event.toolInput?["description"]?.value as? String
                )
            }
            if let transcriptPath {
                scheduleFileSync(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
            }

        case .sessionStarted:
            if event.provider == .codex {
                // WHY: Existing Codex sessions can emit SessionStart on resume,
                // and we still want to refresh the parser baseline/watcher even
                // though the visible session already exists.
                refreshCodexSessionStartTracking(
                    sessionKey: event.sessionKey,
                    transcriptPath: transcriptPath,
                    isInteractive: session.isInteractive
                )
            }

            if event.provider.capabilities.supportsUsageResumeTriggers {
                handleClaudeUsageResumeTrigger(.sessionStart)
            }

        case .stop:
            // A T3 Code delegate's stop, or its chat stopping to wait for one, is not the reply the user is waiting on.
            if sessionStore.stopIsFinalResult(of: session) {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }
            stopFileWatcher(sessionKey: event.sessionKey)
            if let transcriptPath {
                scheduleFileSync(sessionKey: event.sessionKey, transcriptPath: transcriptPath)
            } else if let reply = event.lastAssistantMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !reply.isEmpty {
                sessionStore.recordAssistantMessages(
                    [AssistantMessage(id: UUID().uuidString, text: reply, timestamp: Date())],
                    for: event.sessionKey
                )
            }
            if event.provider == .devin {
                Task { await DevinUsageService.shared.refresh() }
            }

        case .sessionEnded:
            stopTrackingSession(event.sessionKey)
            return

        case .subagentStarted, .subagentStop:
            // Not a "done" moment: the parent turn carries on, and its own Stop plays the sound.
            break

        default:
            if isDone && session.task != .idle {
                SoundService.shared.playNotificationSound(sessionKey: event.sessionKey, isInteractive: session.isInteractive)
            }
        }

        session.resetSleepTimer()
    }

    private func analyzeEmotion(of prompt: String, for session: SessionData) {
        let sessionKey = session.sessionKey
        emotionAnalysisTasks[sessionKey] = Task {
            let result = await analyzeEmotion(prompt)
            guard !Task.isCancelled else { return }
            emotionAnalysisTasks.removeValue(forKey: sessionKey)
            guard let result else { return }
            session.emotionState.recordEmotion(result.emotion, intensity: result.intensity, prompt: prompt)
            startEmotionDecayTimerIfNeeded()
        }
    }

    private func scheduleFileSync(sessionKey: ProviderSessionKey, transcriptPath: String) {
        pendingSyncTasks[sessionKey]?.cancel()
        pendingSyncTasks[sessionKey] = Task {
            await pendingPositionMarks[sessionKey]?.value

            try? await Task.sleep(for: Self.syncDebounce)
            guard !Task.isCancelled else { return }

            let result = await ConversationParser.shared.parseIncremental(
                sessionKey: sessionKey,
                transcriptPath: transcriptPath
            )

            let followed = followedCodexSubagents[sessionKey]
            for subagent in result.subagents {
                followCodexSubagent(subagent, of: followed?.parentKey ?? sessionKey, transcriptPath: transcriptPath)
            }
            if let followed {
                // Named every time, because a dismissed session comes back without its subagents.
                sessionStore.session(for: followed.parentKey)?.linkSubagentSpawn(
                    toolUseId: nil,
                    agentId: sessionKey.rawSessionId,
                    type: nil,
                    description: followed.name
                )
                applyParsedSessionEvents(result.events, for: followed.parentKey, agentId: sessionKey.rawSessionId)
                let lastTurnChange = result.events.last { $0.event == .subagentStarted || $0.event == .subagentStop }
                if lastTurnChange?.event == .subagentStop {
                    followedCodexSubagents[sessionKey]?.isRunning = false
                    stopFileWatcher(sessionKey: sessionKey)
                }
                pendingSyncTasks.removeValue(forKey: sessionKey)
                return
            }

            applyParsedSessionEvents(result.events, for: sessionKey)

            if !result.messages.isEmpty {
                sessionStore.recordAssistantMessages(result.messages, for: sessionKey)
                sessionStore.session(for: sessionKey)?.resetSleepTimer()
            }

            applyReplyUsage(result, for: sessionKey)

            reconcileFileSyncResult(
                result,
                for: sessionKey,
                hasActiveWatcher: fileWatchers[sessionKey] != nil
            )
            refreshCodexThreadMetadataMonitoring()

            pendingSyncTasks.removeValue(forKey: sessionKey)
        }
    }

    /// Codex sends no subagent hooks, but each subagent writes its own transcript. A subagent's
    /// subagents belong to the same session.
    private func followCodexSubagent(
        _ subagent: CodexSubagent,
        of parentKey: ProviderSessionKey,
        transcriptPath: String,
        attempts: Int = codexSubagentLookupAttempts
    ) {
        guard sessionStore.session(for: parentKey) != nil else { return }
        guard let subagentPath = ConversationParser.codexTranscriptPath(
            threadId: subagent.threadId,
            inSessionsOf: transcriptPath
        ) else {
            // The parent can name a subagent just before its transcript exists.
            guard attempts > 1 else {
                logger.warning("No transcript found for a Codex subagent")
                return
            }
            Task {
                try? await Task.sleep(for: Self.codexSubagentLookupInterval)
                followCodexSubagent(subagent, of: parentKey, transcriptPath: transcriptPath, attempts: attempts - 1)
            }
            return
        }

        let subagentKey = ProviderSessionKey(provider: .codex, rawSessionId: subagent.threadId)
        followedCodexSubagents[subagentKey] = FollowedCodexSubagent(
            parentKey: parentKey,
            name: subagent.name,
            transcriptPath: subagentPath
        )
        startFileWatcher(sessionKey: subagentKey, transcriptPath: subagentPath)
        scheduleFileSync(sessionKey: subagentKey, transcriptPath: subagentPath)
    }

    private func resumeFollowingCodexSubagents(of parentKey: ProviderSessionKey) {
        for (subagentKey, followed) in followedCodexSubagents where followed.parentKey == parentKey && followed.isRunning {
            startFileWatcher(sessionKey: subagentKey, transcriptPath: followed.transcriptPath)
            scheduleFileSync(sessionKey: subagentKey, transcriptPath: followed.transcriptPath)
        }
    }

    /// Checks Devin's database while a session's subagents are busy.
    private func followDevinSubagents(of sessionKey: ProviderSessionKey) {
        var followed = followedDevinSessions[sessionKey] ?? FollowedDevinSession()
        followed.quietChecks = 0
        if followed.task == nil {
            let startedAt = followed.startedAt
            followed.task = Task { await checkDevinSubagents(of: sessionKey, activeSince: startedAt) }
        }
        followedDevinSessions[sessionKey] = followed
    }

    private func checkDevinSubagents(of sessionKey: ProviderSessionKey, activeSince startedAt: Date) async {
        let read = readDevinSubagents
        var previous: [DevinSubagent] = []

        while true {
            let subagents = await Task.detached { read(sessionKey.rawSessionId, startedAt) }.value
            guard !Task.isCancelled else { return }
            guard let session = sessionStore.session(for: sessionKey) else {
                followedDevinSessions.removeValue(forKey: sessionKey)
                return
            }

            for subagent in subagents {
                updateDevinSubagent(subagent, in: session)
            }

            let quietChecks = subagents == previous ? (followedDevinSessions[sessionKey]?.quietChecks ?? 0) + 1 : 0
            followedDevinSessions[sessionKey]?.quietChecks = quietChecks
            previous = subagents
            if session.subagents.isEmpty, quietChecks >= Self.maxQuietDevinChecksWithNoneRunning {
                followedDevinSessions.removeValue(forKey: sessionKey)
                return
            }
            if quietChecks >= Self.maxQuietDevinChecksWhileRunning {
                followedDevinSessions[sessionKey]?.task = nil
                return
            }

            try? await Task.sleep(for: devinSubagentCheckInterval)
            guard !Task.isCancelled else { return }
        }
    }

    /// Devin's next event ends the wait by itself; this catches the endings it sends no event for.
    private func followDevinWait(startedBy event: HookEvent, in session: SessionData) {
        // A subagent's event leaves the session waiting on the call it's already following.
        guard let toolUseId = event.toolUseId, toolUseId == session.pendingQuestionToolUseId else { return }
        devinWaitTasks[event.sessionKey]?.cancel()
        // A subagent's own commands would look like the approved one starting.
        let canSeeApproval = event.event == .permissionRequest && session.activeSubagents.isEmpty
        let wait = DevinWait(
            sessionId: event.rawSessionId,
            toolUseId: toolUseId,
            askedAt: Date(),
            approvalProcessId: canSeeApproval ? session.devinProcessId : nil
        )
        devinWaitTasks[event.sessionKey] = Task { await checkDevinWait(wait, askedBy: event) }
    }

    private func checkDevinWait(_ wait: DevinWait, askedBy event: HookEvent) async {
        let read = readDevinWaitEnding
        var lastCheck = wait.askedAt

        while true {
            try? await Task.sleep(for: devinWaitCheckInterval)
            guard !Task.isCancelled else { return }
            let previousCheck = lastCheck
            lastCheck = Date()
            let ending = await Task.detached { read(wait, previousCheck) }.value
            guard !Task.isCancelled, let session = sessionStore.session(for: event.sessionKey) else { return }
            guard let ending else { continue }

            if ending == .declined {
                session.recordPostToolUse(tool: event.tool, toolUseId: wait.toolUseId, success: false)
            }
            session.clearPendingQuestions()
            session.updateTask(ending == .approved ? .working : .idle)
            session.updateProcessingState(isProcessing: ending == .approved)
            session.resetSleepTimer()
            devinWaitTasks.removeValue(forKey: event.sessionKey)
            return
        }
    }

    private func updateDevinSubagent(_ subagent: DevinSubagent, in session: SessionData) {
        guard var followed = followedDevinSessions[session.sessionKey] else { return }

        let isNewlyFinished = subagent.isFinished && !followed.finishedIds.contains(subagent.id)
        if session.subagents[subagent.id] == nil, !subagent.isFinished || isNewlyFinished {
            if let spawn = followed.spawnsById[subagent.id] {
                session.linkSubagentSpawn(
                    toolUseId: spawn.toolUseId,
                    agentId: subagent.id,
                    type: spawn.type,
                    description: spawn.description
                )
            }
            applyDevinSubagentEvent(.subagentStarted, agentId: subagent.id, to: session.sessionKey)
        }
        if let running = session.subagents[subagent.id] {
            followed.spawnsById[subagent.id] = SubagentSpawn(
                toolUseId: running.spawnToolUseId,
                type: running.type,
                description: running.description
            )
        }

        session.moveToolCalls(subagent.toolUseIds, toSubagent: subagent.id)

        if isNewlyFinished {
            followed.finishedIds.insert(subagent.id)
            applyDevinSubagentEvent(.subagentStop, agentId: subagent.id, to: session.sessionKey)
        } else if !subagent.isFinished {
            followed.finishedIds.remove(subagent.id)
        }
        followedDevinSessions[session.sessionKey] = followed
    }

    private func applyDevinSubagentEvent(_ event: NormalizedAgentEvent, agentId: String, to sessionKey: ProviderSessionKey) {
        let parsed = ParsedSessionEvent(
            id: "\(event.rawValue)-\(agentId)",
            event: event,
            status: "processing"
        )
        applyParsedSessionEvents([parsed], for: sessionKey, agentId: agentId)
    }

    private func applyReplyUsage(_ result: ParseResult, for sessionKey: ProviderSessionKey) {
        if let isFastMode = result.isFastMode {
            sessionStore.updateFastMode(isFastMode, for: sessionKey)
        }
        if let contextTokens = result.contextTokens {
            sessionStore.updateContextTokens(contextTokens, peak: result.peakContextTokens, for: sessionKey)
        }
    }

    private func refreshCodexSessionStartTracking(
        sessionKey: ProviderSessionKey,
        transcriptPath: String?,
        isInteractive: Bool
    ) {
        guard let transcriptPath else { return }

        pendingPositionMarks[sessionKey] = Task {
            let marked = await ConversationParser.shared.markCurrentPosition(
                sessionKey: sessionKey,
                transcriptPath: transcriptPath
            )
            applyReplyUsage(marked, for: sessionKey)
        }

        if isInteractive {
            startFileWatcher(sessionKey: sessionKey, transcriptPath: transcriptPath)
        }
    }

    private func pendingSessionStartTimeOverride(for event: HookEvent) -> Date? {
        guard sessionStore.session(for: event.sessionKey) == nil else {
            return nil
        }

        return pendingSessionStartTimes.removeValue(forKey: event.sessionKey)
    }

    private func trimPendingSessionStartTimes(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Self.pendingSessionStartMaxAge)
        pendingSessionStartTimes = pendingSessionStartTimes.filter { _, startTime in
            startTime >= cutoff
        }
    }

    func applyParsedSessionEvents(
        _ events: [ParsedSessionEvent],
        for sessionKey: ProviderSessionKey,
        agentId: String? = nil
    ) {
        guard !events.isEmpty,
              let session = sessionStore.session(for: sessionKey) else { return }

        for event in events {
            _ = sessionStore.process(
                HookEvent(
                    provider: session.provider,
                    rawSessionId: session.rawSessionId,
                    transcriptPath: nil,
                    cwd: session.cwd,
                    event: event.event,
                    status: event.status,
                    tool: event.tool,
                    toolInput: event.toolInput,
                    toolUseId: event.toolUseId,
                    userPrompt: nil,
                    permissionMode: nil,
                    interactive: session.isInteractive,
                    agentId: agentId
                )
            )
        }
        session.resetSleepTimer()
    }

    func reconcileFileSyncResult(_ result: ParseResult, for sessionKey: ProviderSessionKey, hasActiveWatcher: Bool) {
        guard let session = sessionStore.session(for: sessionKey) else { return }

        if !result.messages.isEmpty,
           session.isInteractive,
           hasActiveWatcher,
           session.task == .idle || session.task == .sleeping {
            session.updateTask(.working)
            session.updateProcessingState(isProcessing: true)
        }

        // An interrupt may stop Claude's subagents without a SubagentStop, whatever the parent shows (a background
        // agent's card keeps it waiting); live ones reappear on their next event. Codex's record their own end.
        if result.interrupted, session.provider == .claude {
            session.clearSubagents()
        }
        if result.interrupted && session.task == .working {
            session.updateTask(.idle)
            session.updateProcessingState(isProcessing: false)
        } else if session.task == .waiting,
                  session.pendingQuestions.isEmpty,
                  Date().timeIntervalSince(session.lastActivity) > Self.waitingClearGuard {
            session.updateTask(.working)
        }
    }

    private func reconcileProcessLiveness() {
        let trackedSessions = sessionStore.sessions.values.filter { $0.monitoredProcessId != nil }
        let trackedKeys = Set(trackedSessions.map(\.sessionKey))
        processMissCounts = processMissCounts.filter { trackedKeys.contains($0.key) }

        var endedSessions: [SessionData] = []

        for session in trackedSessions {
            guard let processId = session.monitoredProcessId else { continue }

            if isProcessAlive(processId) {
                processMissCounts.removeValue(forKey: session.sessionKey)
                continue
            }

            let missCount = (processMissCounts[session.sessionKey] ?? 0) + 1
            processMissCounts[session.sessionKey] = missCount

            if missCount >= Self.processMissLimit {
                endedSessions.append(session)
            }
        }

        for session in endedSessions {
            processMissCounts.removeValue(forKey: session.sessionKey)
            handleEvent(
                HookEvent(
                    provider: session.provider,
                    rawSessionId: session.rawSessionId,
                    transcriptPath: nil,
                    cwd: session.cwd,
                    event: .sessionEnded,
                    status: "ended",
                    interactive: session.isInteractive,
                    codexProcessId: session.codexProcessId,
                    codexOrigin: session.codexOrigin
                )
            )
        }

        refreshProcessMonitoring()
    }

    private func reconcileCodexThreadMetadata() {
        scheduleCodexThreadMetadataRefresh()
    }

    private func endClosedCodexSessions(_ sessions: [SessionData]) {
        for session in sessions {
            // WHY: Route archive/delete removal through the normal SessionEnd path so
            // watcher/parser/sound cleanup stays identical to a real end event.
            handleEvent(
                HookEvent(
                    provider: .codex,
                    rawSessionId: session.rawSessionId,
                    transcriptPath: nil,
                    cwd: session.cwd,
                    event: .sessionEnded,
                    status: "ended",
                    interactive: session.isInteractive,
                    codexProcessId: session.codexProcessId,
                    codexOrigin: session.codexOrigin
                )
            )
        }
    }

    func dismissSession(matchingStableId stableId: String) {
        guard let sessionKey = ProviderSessionKey(stableId: stableId) else { return }
        sessionStore.dismissSession(sessionKey)
        // A dismissed agent may still be working; its next event revives the card, which should
        // continue from here rather than replay the transcript.
        stopTrackingSession(sessionKey, keepingTranscriptPosition: true)
    }

    private func stopTrackingSession(_ sessionKey: ProviderSessionKey, keepingTranscriptPosition: Bool = false) {
        pendingSessionStartTimes.removeValue(forKey: sessionKey)
        codexThreadMetadataImmediateRefreshKeys.remove(sessionKey)
        for (subagentKey, followed) in followedCodexSubagents where followed.parentKey == sessionKey {
            stopTrackingSession(subagentKey, keepingTranscriptPosition: keepingTranscriptPosition)
            // A dismissed session's subagents are followed again if it comes back.
            if !keepingTranscriptPosition {
                followedCodexSubagents.removeValue(forKey: subagentKey)
            }
        }
        stopFileWatcher(sessionKey: sessionKey)
        followedDevinSessions[sessionKey]?.task?.cancel()
        followedDevinSessions[sessionKey]?.task = nil
        // A dismissed session's subagents are followed again if it comes back.
        if !keepingTranscriptPosition {
            followedDevinSessions.removeValue(forKey: sessionKey)
        }
        devinWaitTasks.removeValue(forKey: sessionKey)?.cancel()
        pendingSyncTasks.removeValue(forKey: sessionKey)?.cancel()
        pendingPositionMarks.removeValue(forKey: sessionKey)?.cancel()
        emotionAnalysisTasks.removeValue(forKey: sessionKey)?.cancel()
        SoundService.shared.clearCooldown(for: sessionKey)
        if !keepingTranscriptPosition {
            Task { await ConversationParser.shared.resetState(for: sessionKey) }
        }
        refreshProcessMonitoring()
        refreshCodexThreadMetadataMonitoring()
    }

    private func startFileWatcher(sessionKey: ProviderSessionKey, transcriptPath: String) {
        stopFileWatcher(sessionKey: sessionKey)

        let fd = open(transcriptPath, O_EVTONLY)
        guard fd >= 0 else {
            logger.warning("Could not open file for watching: \(transcriptPath)")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.scheduleFileSync(sessionKey: sessionKey, transcriptPath: transcriptPath)
            if sessionKey.provider == .codex {
                self.scheduleCodexCompactionSignalRefresh()
            }
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        fileWatchers[sessionKey] = (source: source, fd: fd)
    }

    private func stopFileWatcher(sessionKey: ProviderSessionKey) {
        guard let watcher = fileWatchers.removeValue(forKey: sessionKey) else { return }
        watcher.source.cancel()
    }

    private func startEmotionDecayTimerIfNeeded() {
        guard emotionDecayTimer == nil else { return }
        let interval = emotionDecayInterval
        emotionDecayTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                var hasScoresLeft = false
                for session in sessionStore.sessions.values {
                    session.emotionState.decayAll()
                    hasScoresLeft = hasScoresLeft || session.emotionState.hasScores
                }
                // Idle until the next recorded emotion restarts the timer.
                guard hasScoresLeft else {
                    emotionDecayTimer = nil
                    return
                }
            }
        }
    }

    private func startSleepRetirementTimerIfNeeded() {
        guard sleepRetirementTimer == nil else { return }
        sleepRetirementTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.sleepRetirementCheckInterval)
                guard let self, !Task.isCancelled else { return }
                retireLongSleepingSessions()
                // Idle until the next event restarts the timer.
                guard !sessionStore.sessions.isEmpty else {
                    sleepRetirementTimer = nil
                    return
                }
            }
        }
    }

    /// Dismisses sessions that have slept too long; like any dismissed session, the next event brings one back.
    func retireLongSleepingSessions(now: Date = Date()) {
        guard let age = sleepRetirementAge() else { return }
        let retired = sessionStore.sessions.values.filter { $0.hasSlept(for: age, now: now) }
        for session in retired {
            dismissSession(matchingStableId: session.id)
        }
    }

    private func refreshProcessMonitoring() {
        let shouldMonitor = sessionStore.sessions.values.contains { $0.monitoredProcessId != nil }

        if shouldMonitor {
            guard processMonitorTask == nil else { return }
            processMonitorTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.processMonitorInterval)
                    guard !Task.isCancelled else { return }
                    self?.reconcileProcessLiveness()
                }
            }
        } else {
            processMonitorTask?.cancel()
            processMonitorTask = nil
            processMissCounts.removeAll()
        }
    }

    private func refreshCodexThreadMetadataMonitoring() {
        let codexSessions = sessionStore.sessions.values.filter(\.isCodexThreadBacked)

        if !codexSessions.isEmpty {
            let interval = codexSessions.contains(where: \.isProcessing)
                ? Self.codexThreadMetadataActiveMonitorInterval
                : Self.codexThreadMetadataIdleMonitorInterval
            guard interval != codexThreadMetadataMonitorInterval else { return }

            let finishedTurn = codexThreadMetadataMonitorInterval == Self.codexThreadMetadataActiveMonitorInterval
            codexThreadMetadataMonitorTask?.cancel()
            codexThreadMetadataMonitorInterval = interval
            codexThreadMetadataMonitorTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled else { return }
                    self?.reconcileCodexThreadMetadata()
                }
            }
            // Codex often names a thread around the end of its first turn; don't make that wait for the idle poll.
            if finishedTurn, codexThreadMetadataAutoRefreshEnabled {
                scheduleCodexThreadMetadataRefresh()
            }
        } else {
            // Only the monitoring-to-idle transition means the last Codex session ended.
            let wasMonitoring = codexThreadMetadataMonitorTask != nil
            codexThreadMetadataMonitorTask?.cancel()
            codexThreadMetadataMonitorTask = nil
            codexThreadMetadataMonitorInterval = nil
            codexThreadMetadataRefreshTask?.cancel()
            codexThreadMetadataRefreshTask = nil
            cancelCodexCompactionSignalRefresh()
            codexThreadMetadataImmediateRefreshKeys.removeAll()
            if wasMonitoring {
                onCodexSessionsEnded()
            }
        }
    }

    private func scheduleInitialCodexThreadMetadataRefreshIfNeeded(for event: HookEvent) {
        guard codexThreadMetadataAutoRefreshEnabled,
              event.provider == .codex,
              event.transcriptPath != nil,
              !codexThreadMetadataImmediateRefreshKeys.contains(event.sessionKey) else {
            return
        }

        codexThreadMetadataImmediateRefreshKeys.insert(event.sessionKey)
        scheduleCodexThreadMetadataRefresh()
    }

    private func scheduleCodexThreadMetadataRefresh() {
        guard codexThreadMetadataRefreshTask == nil else { return }

        let requests = sessionStore.codexThreadMetadataRequests()
        guard !requests.isEmpty else {
            refreshCodexThreadMetadataMonitoring()
            return
        }

        codexThreadMetadataRefreshTask = Task { [weak self] in
            guard let self else { return }
            defer { self.codexThreadMetadataRefreshTask = nil }

            let compactionRequests = self.sessionStore.codexCompactionSignalRequests()
            if !compactionRequests.isEmpty {
                self.lastCodexCompactionSignalRefreshAt = .now
            }
            async let metadataUpdates = self.sessionStore.resolveCodexThreadMetadata(requests)
            async let compactionUpdates = self.sessionStore.resolveCodexCompactionSignals(compactionRequests)
            async let usageRefresh: Void = CodexUsageService.shared.refreshFromAPI()
            let updates = await metadataUpdates
            let signals = await compactionUpdates
            _ = await usageRefresh
            guard !Task.isCancelled else { return }

            let closedSessions = self.sessionStore.applyCodexThreadMetadata(updates)
            self.sessionStore.applyCodexCompactionSignals(signals)
            self.endClosedCodexSessions(closedSessions)
            self.refreshCodexThreadMetadataMonitoring()
        }
    }

    private func scheduleCodexCompactionSignalRefresh() {
        guard codexThreadMetadataAutoRefreshEnabled else { return }
        requestCodexCompactionSignalRefresh()
    }

    private func requestCodexCompactionSignalRefresh() {
        guard codexCompactionSignalRefreshTask == nil else { return }
        let sinceLastRefresh = lastCodexCompactionSignalRefreshAt.map { ContinuousClock.now - $0 }
        scheduleCodexCompactionSignalRefresh(after: Self.codexCompactionRefreshDelay(sinceLastRefresh: sinceLastRefresh))
    }

    nonisolated static func codexCompactionRefreshDelay(sinceLastRefresh: Duration?) -> Duration {
        guard let sinceLastRefresh, sinceLastRefresh < codexCompactionSignalMinRefreshInterval else {
            return codexCompactionSignalRefreshDebounce
        }
        return max(codexCompactionSignalRefreshDebounce, codexCompactionSignalMinRefreshInterval - sinceLastRefresh)
    }

    private func scheduleCodexCompactionSignalRefresh(after delay: Duration) {
        codexCompactionSignalRefreshGeneration += 1
        let generation = codexCompactionSignalRefreshGeneration
        codexCompactionSignalRefreshTask?.cancel()
        codexCompactionSignalRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            await self.refreshCodexCompactionSignals(generation: generation)
        }
    }

    private func refreshCodexCompactionSignals(generation: Int) async {
        let requests = sessionStore.codexCompactionSignalRequests()
        guard !requests.isEmpty else {
            clearCodexCompactionSignalRefreshTask(generation: generation)
            refreshCodexThreadMetadataMonitoring()
            return
        }

        lastCodexCompactionSignalRefreshAt = .now
        let signals = await sessionStore.resolveCodexCompactionSignals(requests)
        guard !Task.isCancelled else {
            clearCodexCompactionSignalRefreshTask(generation: generation)
            return
        }

        sessionStore.applyCodexCompactionSignals(signals)
        clearCodexCompactionSignalRefreshTask(generation: generation)
        refreshCodexThreadMetadataMonitoring()
    }

    private func clearCodexCompactionSignalRefreshTask(generation: Int) {
        guard generation == codexCompactionSignalRefreshGeneration else {
            return
        }

        codexCompactionSignalRefreshTask = nil
    }

    private func cancelCodexCompactionSignalRefresh() {
        codexCompactionSignalRefreshGeneration += 1
        codexCompactionSignalRefreshTask?.cancel()
        codexCompactionSignalRefreshTask = nil
    }

    nonisolated static func defaultProcessAlive(_ processId: Int) -> Bool {
        guard processId > 0, processId <= Int(Int32.max) else { return false }

        errno = 0
        let result = kill(pid_t(processId), 0)
        return result == 0 || errno == EPERM
    }

    func resetTestingHooks() {
        handleClaudeUsageResumeTrigger = { trigger in
            ClaudeUsageServices.shared.handleClaudeResumeTrigger(trigger)
        }
        isProcessAlive = Self.defaultProcessAlive
        readDevinSubagents = { DevinSubagentReader.subagents(ofSession: $0, activeSince: $1) }
        devinSubagentCheckInterval = Self.defaultDevinSubagentCheckInterval
        readDevinWaitEnding = { DevinWaitReader.ending(of: $0, lastCheck: $1) }
        devinWaitCheckInterval = Self.defaultDevinWaitCheckInterval
        analyzeEmotion = { prompt in
            await EmotionAnalyzer.shared.analyze(prompt)
        }
        emotionAnalysisTasks.values.forEach { $0.cancel() }
        emotionAnalysisTasks.removeAll()
        emotionDecayTimer?.cancel()
        emotionDecayTimer = nil
        sleepRetirementTimer?.cancel()
        sleepRetirementTimer = nil
        emotionDecayInterval = EmotionState.decayInterval
        onCodexSessionsEnded = {
            Task { await CodexUsageService.shared.refreshFromAPI() }
        }
        processMonitorTask?.cancel()
        processMonitorTask = nil
        codexThreadMetadataMonitorTask?.cancel()
        codexThreadMetadataMonitorTask = nil
        codexThreadMetadataMonitorInterval = nil
        codexThreadMetadataRefreshTask?.cancel()
        codexThreadMetadataRefreshTask = nil
        cancelCodexCompactionSignalRefresh()
        lastCodexCompactionSignalRefreshAt = nil
        codexThreadMetadataImmediateRefreshKeys.removeAll()
        codexThreadMetadataAutoRefreshEnabled = true
        processMissCounts.removeAll()
        pendingSessionStartTimes.removeAll()
        sleepRetirementAge = Self.defaultSleepRetirementAge
    }

#if DEBUG
    func reconcileProcessLivenessForTesting() {
        reconcileProcessLiveness()
    }

    func reconcileCodexThreadMetadataForTesting() {
        let closedSessions = sessionStore.refreshCodexThreadMetadataForTesting()
        sessionStore.refreshCodexCompactionSignalsForTesting()
        endClosedCodexSessions(closedSessions)
        refreshCodexThreadMetadataMonitoring()
    }

    var codexThreadMetadataMonitorIntervalForTesting: Duration? {
        codexThreadMetadataMonitorInterval
    }

    var isEmotionDecayTimerRunningForTesting: Bool {
        emotionDecayTimer != nil
    }

    func setEmotionDecayIntervalForTesting(_ interval: Duration) {
        emotionDecayInterval = interval
    }

    func setCodexThreadMetadataAutoRefreshEnabledForTesting(_ enabled: Bool) {
        codexThreadMetadataAutoRefreshEnabled = enabled
    }

    func requestCodexCompactionSignalRefreshForTesting() {
        requestCodexCompactionSignalRefresh()
    }

    func setPendingSessionStartTimeForTesting(_ startTime: Date, sessionKey: ProviderSessionKey) {
        pendingSessionStartTimes[sessionKey] = startTime
    }

    func pendingSessionStartTimeForTesting(sessionKey: ProviderSessionKey) -> Date? {
        pendingSessionStartTimes[sessionKey]
    }

    func hasFileWatcherForTesting(sessionKey: ProviderSessionKey) -> Bool {
        fileWatchers[sessionKey] != nil
    }
#endif

}
