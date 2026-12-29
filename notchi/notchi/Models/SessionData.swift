import Foundation
struct PendingQuestion {
    static let freeTextOptionLabel = String(localized: "Type something")
    private static let rawFreeTextOptionLabel = "Type something"

    let question: String
    let header: String?
    let options: [(label: String, description: String?)]

    static func isFreeTextOptionLabel(_ label: String, localizedLabel: String = freeTextOptionLabel) -> Bool {
        let normalized = normalizedFreeTextLabel(label)
        return [rawFreeTextOptionLabel, localizedLabel].contains {
            normalized.caseInsensitiveCompare(normalizedFreeTextLabel($0)) == .orderedSame
        }
    }

    private static func normalizedFreeTextLabel(_ label: String) -> String {
        label.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}

extension PendingQuestion: Equatable {
    static func == (lhs: PendingQuestion, rhs: PendingQuestion) -> Bool {
        lhs.question == rhs.question && lhs.header == rhs.header
            && lhs.options.elementsEqual(rhs.options) { $0.label == $1.label && $0.description == $1.description }
    }
}

@MainActor
@Observable
final class SessionData: Identifiable {
    let id: String
    let provider: AgentProvider
    let rawSessionId: String
    let sessionKey: ProviderSessionKey
    let cwd: String
    let sessionStartTime: Date
    let spriteXPosition: CGFloat
    let spriteYOffset: CGFloat
    let isInteractive: Bool

    private(set) var task: NotchiTask = .idle
    let emotionState = EmotionState()
    var state: NotchiState {
        NotchiState(
            task: task == .working && isReading ? .reading : task,
            emotion: emotionState.currentEmotion,
            spriteFamily: provider.spriteFamily
        )
    }
    /// Whether a web lookup shows the reading sprite in place of the working one; `task` stays `.working`.
    private var isReading = false
    /// The web lookups of each agent that shows reading, by subagent id; nil is the session itself.
    @ObservationIgnored private var webLookups: [String?: WebLookups] = [:]
    private(set) var isProcessing: Bool = false
    private(set) var lastActivity: Date
    private(set) var recentEvents: [SessionEvent] = []
    private(set) var recentAssistantMessages: [AssistantMessage] = []
    private(set) var lastUserPrompt: String?
    private(set) var lastUserPromptHasAttachments: Bool = false
    private(set) var lastUserPromptImageAttachments: [UserPromptImageAttachment] = []
    private(set) var lastUserPromptHasOtherAttachments: Bool = false
    private(set) var promptSubmitTime: Date?
    private(set) var permissionMode: String = "default"
    private(set) var isFastMode = false
    private(set) var contextTokens: Int?
    private(set) var contextWindowTokens = SessionData.standardContextWindow
    private(set) var gitBranch: String?
    private(set) var gitPullRequest: GitPullRequest?
    private(set) var pendingQuestions: [PendingQuestion] = []
    private(set) var pendingQuestionResponseContext: PendingQuestionResponseContext?
    /// The subagent whose card is pending; nil when the card is the session's own.
    private(set) var pendingQuestionAgentId: String?
    private(set) var pendingQuestionToolUseId: String?
    private(set) var subagents: [String: Subagent] = [:]
    /// Subagents that finished since the last prompt, kept for the activity feed.
    private var finishedSubagents: [String: Subagent] = [:]
    /// Every subagent that finished, with the call that started it. Hooks run as separate processes, so a
    /// finished subagent's last tool event can land after its stop; being listed here keeps it from coming
    /// back, and gives it its name again if it's continued after the feed was cleared.
    @ObservationIgnored private var finishedSubagentSpawns: [String: SubagentSpawn] = [:]
    @ObservationIgnored private var pendingSubagentSpawns: [SubagentSpawn] = []
    /// Agent calls whose result named their subagent before its start event arrived.
    @ObservationIgnored private var linkedSubagentSpawns: [String: SubagentSpawn] = [:]
    private(set) var currentSpinnerVerb: String
    private(set) var claudeProcessId: Int?
    /// Raw `CLAUDE_CONFIG_DIR` the session ran with; nil for the default Claude account.
    private(set) var claudeConfigDir: String?
    /// The session's Claude config directory on disk; nil when unknown.
    private(set) var claudeConfigDirectory: URL?
    /// The T3 Code thread the session runs in; nil outside T3 Code.
    private(set) var t3ThreadId: String?
    /// The Rex pane the session runs in; nil outside Rex.
    private(set) var rexPaneId: String?
    private(set) var devinProcessId: Int?
    /// Set for a session on Devin's servers, which has no local process or folder.
    private(set) var devinCloudSession: DevinCloudSessionInfo?
    /// Set for a T3 Code thread on another Mac, which has no local process, transcript or folder.
    private(set) var t3RemoteThread: T3RemoteThreadInfo?
    /// The prompt `showConversation` last put in the feed.
    @ObservationIgnored private var conversationPrompt: (id: String?, text: String?) = (nil, nil)
    private(set) var codexProcessId: Int?
    private(set) var codexOrigin: CodexOrigin?
    private(set) var hostBundleIdentifier: String?
    private(set) var codexTitle: String?
    private(set) var claudeSessionName: String?
    private(set) var codexTranscriptPath: String?
    private(set) var codexArchived: Bool = false
    private(set) var hasResolvedCodexThread: Bool = false
    private(set) var codexCompactionSignal: CodexCompactionSignal?

    private var sleepTimer: Task<Void, Never>?

    private static let maxEvents = 20
    // A denied or failed call starts no subagent, so only Stop would otherwise drain it.
    static let maxPendingSubagentSpawns = 32
    private static let maxFinishedSubagents = 32
    private static let storedPromptMaxLength = 2000
    nonisolated static let maxAssistantMessages = 10
    static let defaultSleepDelay: Duration = .seconds(300)
    static var sleepDelay = defaultSleepDelay
    static let defaultMinimumReadingDuration: Duration = .seconds(5)
    /// Keeps a quick web lookup from flickering the reading sprite.
    static var minimumReadingDuration = defaultMinimumReadingDuration
    static let defaultMaximumReadingDuration: Duration = .seconds(60)
    /// A denied or cancelled web lookup never reports finishing, so only this or a later tool call ends its reading.
    static var maximumReadingDuration = defaultMaximumReadingDuration

    var projectName: String {
        if devinCloudSession != nil { return DevinCloudSessionInfo.providerName }
        if t3RemoteThread != nil { return T3RemoteThreadInfo.appName }
        return Self.projectName(forDirectory: cwd)
    }

    /// The name its provider gave the session, shown in place of the project.
    var providerSessionName: String? {
        claudeSessionName ?? devinCloudSession?.title ?? t3RemoteThread?.title
    }

    /// notchi can come across a thread on another Mac long after its prompt, so T3 Code says when the work began.
    var workingSince: Date? {
        t3RemoteThread?.workingSince ?? promptSubmitTime
    }

    // T3 Code runs project-less threads in `<base>/scratch/<date>-<prompt words>-<id>`, where <id> is the
    // thread UUID's last 8 characters, or, when that folder is taken, all 32 plus an optional random 8.
    // Exact lengths keep a long last prompt word from being read as the id.
    nonisolated private static let t3ScratchParentName = "scratch"
    nonisolated private static let t3FullThreadId = #/[a-z0-9]{32}/#
    nonisolated private static let t3ScratchFolder =
        #/^\d{4}-\d{2}-\d{2}-(?<words>[a-z0-9-]+?)-(?:[a-z0-9]{8}|[a-z0-9]{32}(?:-[a-z0-9]{8})?)$/#

    /// The folder's name, or for a T3 Code scratch folder the prompt words it was named after.
    nonisolated static func projectName(forDirectory directory: String) -> String {
        let folder = (directory as NSString).lastPathComponent
        let parent = ((directory as NSString).deletingLastPathComponent as NSString).lastPathComponent
        guard parent == t3ScratchParentName,
              let match = folder.wholeMatch(of: t3ScratchFolder),
              // A word-less `<date>-<full id>-<random>` folder would otherwise read its id as the words.
              match.words.wholeMatch(of: t3FullThreadId) == nil else {
            return folder
        }
        return match.words.replacingOccurrences(of: "-", with: " ")
    }

    var currentModeDisplay: String? {
        switch permissionMode {
        case "plan": return String(localized: "Plan Mode")
        case "acceptEdits": return String(localized: "Accept Edits")
        case "auto": return String(localized: "Auto")
        case "dontAsk": return String(localized: "Don't Ask")
        case "bypassPermissions": return String(localized: "Bypass")
        case CodexPermissionMode.readOnly: return String(localized: "Read Only")
        case CodexPermissionMode.standard: return String(localized: "Default")
        case CodexPermissionMode.fullAccess: return String(localized: "Full Access")
        default: return nil
        }
    }

    var activityPreview: String? {
        if let lastEvent = recentEvents.last {
            return lastEvent.description ?? lastEvent.tool ?? lastEvent.type
        }
        if let lastMessage = recentAssistantMessages.last {
            return String(lastMessage.text.prefix(50))
        }
        return nil
    }

    var isCodexProcessMonitored: Bool {
        provider == .codex && codexProcessId != nil && (codexOrigin == .cli || hostBundleIdentifier != nil)
    }

    /// The agent process whose exit ends this session, when notchi knows it.
    var monitoredProcessId: Int? {
        provider == .codex && !isCodexProcessMonitored ? nil : hostProcessId
    }

    var isCodexThreadBacked: Bool {
        provider == .codex && codexTranscriptPath != nil
    }

    var hostProcessId: Int? {
        switch provider {
        case .claude:
            claudeProcessId
        case .codex:
            codexProcessId
        case .devin:
            devinProcessId
        }
    }

    // Sprite positioning constants (normalized 0..1 range for X, points for Y)
    private static let xPositionMin: CGFloat = 0.05
    private static let xPositionRange: CGFloat = 0.90
    private static let xMinSeparation: CGFloat = 0.15
    private static let xCollisionRetries = 10
    private static let xNudgeStep: CGFloat = 0.23

    private static let yOffsetBase: CGFloat = -5.0
    private static let yOffsetRange: UInt = 51

    init(
        sessionKey: ProviderSessionKey,
        cwd: String,
        isInteractive: Bool = true,
        existingXPositions: [CGFloat] = [],
        sessionStartTime: Date = Date()
    ) {
        self.id = sessionKey.stableId
        self.provider = sessionKey.provider
        self.rawSessionId = sessionKey.rawSessionId
        self.sessionKey = sessionKey
        self.cwd = cwd
        self.isInteractive = isInteractive
        self.sessionStartTime = sessionStartTime
        self.lastActivity = sessionStartTime
        self.currentSpinnerVerb = SpinnerVerbs.providerVerb(for: sessionKey.provider)

        let hash = UInt(bitPattern: sessionKey.stableId.hashValue)
        self.spriteXPosition = Self.resolveXPosition(hash: hash, existingPositions: existingXPositions)
        self.spriteYOffset = Self.resolveYOffset(hash: hash)
    }

    nonisolated deinit {}

    convenience init(
        sessionId: String,
        provider: AgentProvider = .claude,
        cwd: String,
        isInteractive: Bool = true,
        existingXPositions: [CGFloat] = [],
        sessionStartTime: Date = Date()
    ) {
        self.init(
            sessionKey: ProviderSessionKey(provider: provider, rawSessionId: sessionId),
            cwd: cwd,
            isInteractive: isInteractive,
            existingXPositions: existingXPositions,
            sessionStartTime: sessionStartTime
        )
    }

    private static func resolveXPosition(hash: UInt, existingPositions: [CGFloat]) -> CGFloat {
        let initialCandidate = xPositionMin + CGFloat(hash % 900) / 1000.0
        var bestCandidate = initialCandidate
        var bestMinimumSeparation = minimumSeparation(for: initialCandidate, existingPositions: existingPositions)

        for attempt in 0...xCollisionRetries {
            let candidate = wrappedXPosition(initialCandidate + (CGFloat(attempt) * xNudgeStep))
            let minimumSeparation = minimumSeparation(for: candidate, existingPositions: existingPositions)

            if minimumSeparation >= xMinSeparation {
                return candidate
            }

            if minimumSeparation > bestMinimumSeparation {
                bestCandidate = candidate
                bestMinimumSeparation = minimumSeparation
            }
        }

        return bestCandidate
    }

    private static func wrappedXPosition(_ value: CGFloat) -> CGFloat {
        let offset = (value - xPositionMin).truncatingRemainder(dividingBy: xPositionRange)
        let normalizedOffset = offset >= 0 ? offset : offset + xPositionRange
        return normalizedOffset + xPositionMin
    }

    private static func minimumSeparation(for candidate: CGFloat, existingPositions: [CGFloat]) -> CGFloat {
        existingPositions.map { abs($0 - candidate) }.min() ?? .greatestFiniteMagnitude
    }

#if DEBUG
    static func resolveXPositionForTesting(hash: UInt, existingPositions: [CGFloat]) -> CGFloat {
        resolveXPosition(hash: hash, existingPositions: existingPositions)
    }
#endif

    private static func resolveYOffset(hash: UInt) -> CGFloat {
        let yBits = (hash >> 8) & 0xFF
        return yOffsetBase - CGFloat(yBits % yOffsetRange)
    }

    func updateTask(_ newTask: NotchiTask) {
        if newTask == .working, task == .compacting, hasActiveCodexCompactionSignal {
            lastActivity = Date()
            return
        }

        task = newTask
        lastActivity = Date()
        if newTask == .idle {
            stopReading(agentId: nil)
        }
    }

    /// Shows the reading sprite for a subagent, or for the session itself when `agentId` is nil.
    func startReading(toolUseId: String?, agentId: String?) {
        guard agentId.map({ subagents[$0] != nil }) ?? true else { return }
        endReadingIfMovedOn(agentId: agentId)
        let previous = webLookups[agentId]
        previous?.timer.cancel()
        let start = ContinuousClock.now
        webLookups[agentId] = WebLookups(
            runningToolUseIds: (previous?.runningToolUseIds ?? []).union([toolUseId]),
            latestStart: start,
            timer: readingTimer(until: start + Self.maximumReadingDuration, agentId: agentId)
        )
        setReading(true, agentId: agentId)
    }

    /// Ends the reading once its minimum passes, unless another lookup is still running.
    func finishReading(toolUseId: String?, agentId: String?) {
        guard var lookups = webLookups[agentId], lookups.runningToolUseIds.remove(toolUseId) != nil else { return }
        if lookups.runningToolUseIds.isEmpty {
            lookups.timer.cancel()
            lookups.timer = readingTimer(until: lookups.latestStart + Self.minimumReadingDuration, agentId: agentId)
        }
        webLookups[agentId] = lookups
    }

    /// Call when a tool starts. Tools called together start almost at once, so one starting past the
    /// minimum means the lookups are over, even one that never reported finishing.
    func endReadingIfMovedOn(agentId: String?) {
        guard let lookups = webLookups[agentId],
              ContinuousClock.now >= lookups.latestStart + Self.minimumReadingDuration else { return }
        stopReading(agentId: agentId)
    }

    private func readingTimer(until end: ContinuousClock.Instant, agentId: String?) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(until: end, clock: .continuous)
            guard !Task.isCancelled else { return }
            stopReading(agentId: agentId)
        }
    }

    private func stopReading(agentId: String?) {
        guard let lookups = webLookups.removeValue(forKey: agentId) else { return }
        lookups.timer.cancel()
        setReading(false, agentId: agentId)
    }

    private func setReading(_ reading: Bool, agentId: String?) {
        if let agentId {
            subagents[agentId]?.isReading = reading
        } else {
            isReading = reading
        }
    }

    private var hasActiveCodexCompactionSignal: Bool {
        guard provider == .codex,
              isProcessing,
              let signal = codexCompactionSignal,
              signal.tokenLimitReached else {
            return false
        }

        if let promptSubmitTime, signal.observedAt < promptSubmitTime {
            return false
        }

        return true
    }

    func updateProcessingState(isProcessing: Bool) {
        self.isProcessing = isProcessing
        lastActivity = Date()
    }

    private nonisolated static let taskNotificationMarker = "<task-notification>"
    private nonisolated static let harnessInjectedPromptMarkers = [
        taskNotificationMarker,
        "<system-reminder>",
        "[SYSTEM NOTIFICATION",
        "<agent-message",
        // T3 Code's wake-up when a delegate finishes.
        "Delegated task node:",
    ]

    /// Claude's wake-up when background work, like a subagent, finishes.
    nonisolated static func isTaskNotificationPrompt(_ prompt: String?) -> Bool {
        prompt?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(taskNotificationMarker) == true
    }

    nonisolated static func isHarnessInjectedPrompt(_ prompt: String?) -> Bool {
        guard let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return harnessInjectedPromptMarkers.contains { trimmed.hasPrefix($0) }
    }

    // Claude Code wraps pasted text in <pasted_content id="…"> tags before it reaches the transcript.
    private nonisolated static let pastedContentTagPattern = /\s*<\/?pasted_content id="[^"]*">\s*/

    nonisolated static func strippingPastedContentTags(_ prompt: String) -> String {
        prompt.replacing(pastedContentTagPattern) { _ in " " }
    }

    // After a Stop that also cancelled delegates, T3 Code puts a note about them ahead of the user's next message.
    private nonisolated static let t3StopNotePrefix = "Note: Stop on this thread"
    private nonisolated static let t3StopNoteUserMessageMarker = "\n\nUser message:\n"

    /// The user's own message from a prompt T3 Code prefixed with its stop note; other prompts unchanged.
    nonisolated static func strippingT3StopNote(_ prompt: String) -> String {
        guard prompt.hasPrefix(t3StopNotePrefix),
              let marker = prompt.range(of: t3StopNoteUserMessageMarker) else { return prompt }
        return String(prompt[marker.upperBound...])
    }

    func recordUserPrompt(
        _ prompt: String?,
        hasAttachments: Bool = false,
        imageAttachments: [UserPromptImageAttachment] = [],
        hasOtherAttachments: Bool = false
    ) {
        let now = Date()
        if Self.isHarnessInjectedPrompt(prompt) {
            promptSubmitTime = now
            lastActivity = now
            if provider == .codex {
                codexCompactionSignal = nil
            }
            return
        }
        let normalizedPrompt = provider == .claude
            ? prompt.map(Self.strippingT3StopNote).map(Self.strippingPastedContentTags)
            : prompt
        if let trimmedPrompt = normalizedPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedPrompt.isEmpty {
            lastUserPrompt = String(trimmedPrompt.prefix(Self.storedPromptMaxLength))
        } else {
            lastUserPrompt = nil
        }
        lastUserPromptHasAttachments = hasAttachments
        lastUserPromptImageAttachments = imageAttachments
        lastUserPromptHasOtherAttachments = hasOtherAttachments
        promptSubmitTime = now
        if provider == .codex {
            codexCompactionSignal = nil
        }
        lastActivity = now
    }

    func advanceSpinnerVerbForReply() {
        currentSpinnerVerb = SpinnerVerbs.nextWorkingVerb(after: currentSpinnerVerb)
    }

    func updatePermissionMode(_ mode: String) {
        permissionMode = mode
    }

    func updateFastMode(_ isFastMode: Bool) {
        self.isFastMode = isFastMode
    }

    nonisolated static let standardContextWindow = 200_000
    nonisolated static let extendedContextWindow = 1_000_000

    // Transcripts don't record the window, so a session is taken as 1M once it has outgrown 200k.
    func updateContextTokens(_ tokens: Int, peak: Int? = nil) {
        contextTokens = tokens
        if max(tokens, peak ?? 0) > Self.standardContextWindow {
            contextWindowTokens = Self.extendedContextWindow
        }
    }

    func updateGitBranch(_ branch: String?) {
        gitBranch = branch
    }

    func updateT3ThreadId(_ threadId: String?) {
        guard let threadId, !threadId.isEmpty else { return }
        t3ThreadId = threadId
    }

    func updateRexPaneId(_ paneId: String?) {
        guard let paneId, !paneId.isEmpty else { return }
        rexPaneId = paneId
    }

    func updateGitPullRequest(_ pullRequest: GitPullRequest?) {
        gitPullRequest = pullRequest
    }

    func updateClaudeAccount(configDir: String?, transcriptPath: String?) {
        guard provider == .claude else { return }
        claudeConfigDir = configDir
        claudeConfigDirectory = Self.claudeConfigDirectory(transcriptPath: transcriptPath, rawConfigDir: configDir)
    }

    /// Transcripts live at `<config dir>/projects/...`; that path is absolute and normalized, unlike
    /// the raw `CLAUDE_CONFIG_DIR`, which can be relative to wherever Claude was launched.
    nonisolated static func claudeConfigDirectory(transcriptPath: String?, rawConfigDir: String?) -> URL? {
        if let transcriptPath, let projects = transcriptPath.range(of: "/projects/", options: .backwards) {
            return URL(fileURLWithPath: String(transcriptPath[..<projects.lowerBound]), isDirectory: true)
        }
        if let rawConfigDir, rawConfigDir.hasPrefix("/") {
            return URL(fileURLWithPath: rawConfigDir, isDirectory: true)
        }
        return nil
    }

    func updateClaudeRuntime(processId: Int?) {
        guard provider == .claude,
              let processId,
              Self.isValidProcessId(processId) else { return }

        claudeProcessId = processId
    }

    func updateCodexRuntime(processId: Int?, origin: CodexOrigin?) {
        guard provider == .codex else { return }

        if let processId, Self.isValidProcessId(processId) {
            codexProcessId = processId
        }

        if let origin {
            codexOrigin = origin
        }
    }

    func updateDevinRuntime(processId: Int?) {
        guard provider == .devin,
              let processId,
              Self.isValidProcessId(processId) else { return }

        devinProcessId = processId
    }

    func updateDevinCloudSession(_ info: DevinCloudSessionInfo) {
        devinCloudSession = info
        gitPullRequest = info.pullRequest
    }

    func updateT3RemoteThread(_ info: T3RemoteThreadInfo) {
        t3RemoteThread = info
        gitBranch = info.branch
        gitPullRequest = info.pullRequest
    }

    private static func isValidProcessId(_ processId: Int) -> Bool {
        processId > 0 && processId <= Int(pid_t.max)
    }

    func updateHostBundleIdentifier(_ bundleIdentifier: String?) {
        hostBundleIdentifier = bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
    }

    func updateClaudeSessionName(_ name: String?) {
        let name = name.map { $0.truncatedForPrompt() }.flatMap { $0.isEmpty ? nil : $0 }
        guard provider == .claude, name != claudeSessionName else { return }
        claudeSessionName = name
    }

    func updateCodexTitle(_ title: String?) {
        guard provider == .codex,
              let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return }

        codexTitle = title.truncatedForPrompt()
    }

    func updateCodexThreadMetadata(transcriptPath: String, metadata: CodexThreadMetadata?) {
        guard provider == .codex else { return }

        let trimmedPath = transcriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return }

        if codexTranscriptPath != trimmedPath {
            hasResolvedCodexThread = false
        }
        codexTranscriptPath = trimmedPath

        guard let metadata else { return }
        hasResolvedCodexThread = true
        updateCodexTitle(metadata.title)
        codexArchived = metadata.archived
    }

    func updateCodexCompactionSignal(_ signal: CodexCompactionSignal?) {
        guard provider == .codex else { return }

        guard let signal else {
            codexCompactionSignal = nil
            return
        }

        // WHY: the latest sqlite row can belong to the previous turn until Codex
        // writes this turn's usage row, so don't let it re-enter compacting.
        if let promptSubmitTime, signal.observedAt < promptSubmitTime {
            return
        }

        codexCompactionSignal = signal

        guard isProcessing else { return }

        if signal.tokenLimitReached {
            updateTask(.compacting)
        } else if task == .compacting {
            updateTask(.working)
        }
    }

    func setPendingQuestions(
        _ questions: [PendingQuestion],
        responseContext: PendingQuestionResponseContext? = nil,
        agentId: String? = nil,
        toolUseId: String? = nil
    ) {
        pendingQuestions = questions
        pendingQuestionResponseContext = responseContext
        pendingQuestionAgentId = agentId
        pendingQuestionToolUseId = toolUseId
        lastActivity = Date()
    }

    func clearPendingQuestions() {
        pendingQuestions = []
        pendingQuestionResponseContext = nil
        pendingQuestionAgentId = nil
        pendingQuestionToolUseId = nil
    }

    /// The subagent whose card is pending, while it's still tracked; a card left by a vanished one counts as the session's own.
    var pendingQuestionLiveAgentId: String? {
        pendingQuestionAgentId.flatMap { subagents[$0] == nil ? nil : $0 }
    }

    /// True while a card is pending that `agentId` raised (nil: the session's own agent).
    func isPendingQuestion(ownedBy agentId: String?) -> Bool {
        !pendingQuestions.isEmpty && pendingQuestionLiveAgentId == agentId
    }

    /// notchi answered or dismissed the card; `relayed` says whether its agent received the answer.
    /// A subagent's answer doesn't wake a parent whose own turn already ended.
    func resolvePendingQuestion(relayed: Bool) {
        let owner = pendingQuestionLiveAgentId
        clearPendingQuestions()
        guard let owner else {
            updateTask(relayed ? .working : .idle)
            return
        }
        if relayed {
            subagents[owner]?.task = .working
        }
        updateTask(isProcessing ? .working : .idle)
    }

    /// Records a tool call in the activity of the subagent that made it, or in the session's own (nil).
    func recordPreToolUse(tool: String?, toolInput: [String: Any]?, toolUseId: String?, agentId: String? = nil) {
        let event = SessionEvent(
            timestamp: Date(),
            type: "PreToolUse",
            tool: tool,
            status: .running,
            toolUseId: toolUseId,
            description: SessionEvent.deriveDescription(tool: tool, toolInput: toolInput)
        )
        updateEvents(ofAgent: agentId) { $0.append(event) }
    }

    func recordPostToolUse(tool: String?, toolUseId: String?, success: Bool, agentId: String? = nil) {
        let status: ToolStatus = success ? .success : .error
        updateEvents(ofAgent: agentId) { events in
            if let toolUseId,
               let index = events.lastIndex(where: { $0.toolUseId == toolUseId && $0.status == .running }) {
                events[index].status = status
            } else {
                events.append(SessionEvent(
                    timestamp: Date(),
                    type: "PostToolUse",
                    tool: tool,
                    status: status,
                    toolUseId: toolUseId,
                    description: nil
                ))
            }
        }
    }

    /// Moves tool calls that turned out to be a subagent's out of the session's own activity.
    func moveToolCalls(_ toolUseIds: Set<String>, toSubagent agentId: String) {
        let moved = recentEvents.filter { $0.toolUseId.map(toolUseIds.contains) ?? false }
        guard !moved.isEmpty, feedSubagent(id: agentId) != nil else { return }

        let movedIds = Set(moved.map(\.id))
        recentEvents.removeAll { movedIds.contains($0.id) }
        updateEvents(ofAgent: agentId) { events in
            for event in moved {
                // The call itself may have moved before its result arrived.
                if let index = events.firstIndex(where: { $0.toolUseId == event.toolUseId }) {
                    events[index].status = event.status
                } else {
                    events.append(event)
                }
            }
        }
    }

    private func updateEvents(ofAgent agentId: String?, _ update: (inout [SessionEvent]) -> Void) {
        func updateAndTrim(_ events: inout [SessionEvent]) {
            update(&events)
            events.removeFirst(max(0, events.count - Self.maxEvents))
        }

        if let agentId {
            if var subagent = subagents[agentId] {
                updateAndTrim(&subagent.events)
                subagents[agentId] = subagent
            } else if var subagent = finishedSubagents[agentId] {
                updateAndTrim(&subagent.events)
                finishedSubagents[agentId] = subagent
            }
        } else {
            updateAndTrim(&recentEvents)
        }
        lastActivity = Date()
    }

    var activeSubagents: [Subagent] {
        Self.inStartOrder(subagents.values)
    }

    /// The running subagents and those that finished since the last prompt.
    var feedSubagents: [Subagent] {
        Self.inStartOrder(Array(subagents.values) + finishedSubagents.values)
    }

    func feedSubagent(id: String) -> Subagent? {
        subagents[id] ?? finishedSubagents[id]
    }

    /// Reconciling can add several at once; the id keeps their order, and so their places, stable.
    private static func inStartOrder(_ subagents: some Sequence<Subagent>) -> [Subagent] {
        subagents.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    func recordSubagentSpawn(toolUseId: String?, type: String?, description: String?) {
        pendingSubagentSpawns.append(SubagentSpawn(toolUseId: toolUseId, type: type, description: description))
        if pendingSubagentSpawns.count > Self.maxPendingSubagentSpawns {
            pendingSubagentSpawns.removeFirst()
        }
    }

    /// Links a parent's Agent call to the subagent its result names, fixing a label matched by order.
    func linkSubagentSpawn(toolUseId: String?, agentId: String, type: String?, description: String?) {
        let spawn = SubagentSpawn(toolUseId: toolUseId, type: type, description: description)
        if let toolUseId {
            pendingSubagentSpawns.removeAll { $0.toolUseId == toolUseId }
        }
        if let previousLabel = subagents[agentId]?.label {
            subagents[agentId]?.adopt(spawn)
            relabelPendingQuestion(ofSubagent: agentId, previousLabel: previousLabel)
        } else if finishedSubagentSpawns[agentId] != nil {
            // A foreground agent's result lands after it ended.
            finishedSubagentSpawns[agentId] = spawn
            finishedSubagents[agentId]?.adopt(spawn)
        } else {
            linkedSubagentSpawns[agentId] = spawn
        }
    }

    /// A start event is authoritative, so it also resumes an agent continued under an id that finished before.
    /// Claude continues an agent by messaging it, so there's no new Agent call to match to a resumed one.
    func startSubagent(id: String, type: String?) {
        let finishedSpawn = finishedSubagentSpawns.removeValue(forKey: id)
        guard var resumed = finishedSubagents.removeValue(forKey: id) else {
            if let finishedSpawn {
                linkedSubagentSpawns[id] = finishedSpawn
            }
            trackSubagent(id: id, type: type)
            return
        }
        resumed.task = .working
        resumed.startedAt = Date()
        resumed.finishedAt = nil
        subagents[id] = resumed
        lastActivity = Date()
    }

    func updateSubagentTask(id: String, type: String?, task: NotchiTask) {
        trackSubagent(id: id, type: type)
        subagents[id]?.task = task
        lastActivity = Date()
    }

    func finishSubagent(id: String) {
        linkedSubagentSpawns.removeValue(forKey: id)
        stopReading(agentId: id)
        guard var subagent = subagents.removeValue(forKey: id) else {
            // A repeated stop, or the first notchi hears of it.
            finishedSubagentSpawns[id] = finishedSubagentSpawns[id]
                ?? SubagentSpawn(toolUseId: nil, type: nil, description: nil)
            return
        }
        finishedSubagentSpawns[id] = SubagentSpawn(
            toolUseId: subagent.spawnToolUseId,
            type: subagent.type,
            description: subagent.description
        )
        subagent.finishedAt = Date()
        finishedSubagents[id] = subagent
        if finishedSubagents.count > Self.maxFinishedSubagents,
           let oldest = finishedSubagents.values.min(by: { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }) {
            finishedSubagents.removeValue(forKey: oldest.id)
        }
    }

    /// Keeps only the subagents the provider still reports running, adding any notchi never saw start.
    func reconcileSubagents(running: [RunningSubagent]) {
        let runningIds = Set(running.map(\.id))
        for id in subagents.keys where !runningIds.contains(id) {
            finishSubagent(id: id)
        }
        // The running list can be a moment behind a SubagentStop notchi already handled.
        for reported in running where finishedSubagentSpawns[reported.id] == nil {
            if subagents[reported.id] == nil {
                subagents[reported.id] = Subagent(
                    id: reported.id,
                    type: reported.agentType,
                    description: reported.description,
                    task: .working,
                    startedAt: Date()
                )
            } else if subagents[reported.id]?.description == nil {
                subagents[reported.id]?.description = reported.description
            }
        }
    }

    /// Spawns still unmatched when the parent stops never started a subagent.
    func clearSubagentSpawns() {
        pendingSubagentSpawns = []
        linkedSubagentSpawns = [:]
    }

    /// Drops the running subagents without counting them as finished, so any still alive can reappear.
    func clearSubagents() {
        subagents.keys.forEach { stopReading(agentId: $0) }
        subagents = [:]
        clearSubagentSpawns()
    }

    private func trackSubagent(id: String, type: String?) {
        guard subagents[id] == nil, finishedSubagentSpawns[id] == nil else { return }
        var subagent = Subagent(id: id, type: type, task: .working, startedAt: Date())
        if let spawn = linkedSubagentSpawns.removeValue(forKey: id) ?? takePendingSubagentSpawn(type: type) {
            subagent.adopt(spawn)
        }
        subagents[id] = subagent
        lastActivity = Date()
    }

    /// Takes the oldest spawn of the same type, since parallel spawns of one type start in call order;
    /// a spawn that named no type matches whatever default its subagent reports.
    private func takePendingSubagentSpawn(type: String?) -> SubagentSpawn? {
        guard let index = pendingSubagentSpawns.firstIndex(where: { $0.type == type })
            ?? pendingSubagentSpawns.firstIndex(where: { $0.type == nil }) else { return nil }
        return pendingSubagentSpawns.remove(at: index)
    }

    /// A subagent's permission card is headed by its label, so a corrected label moves onto the card too.
    private func relabelPendingQuestion(ofSubagent agentId: String, previousLabel: String) {
        guard pendingQuestionAgentId == agentId, let label = subagents[agentId]?.label else { return }
        pendingQuestions = pendingQuestions.map { question in
            guard question.header == previousLabel else { return question }
            return PendingQuestion(question: question.question, header: label, options: question.options)
        }
    }

    /// Replaces the feed with the newest exchange of a Devin cloud session or a T3 Code thread on another
    /// Mac, whose conversation arrives whole in place of hook events. A new prompt restarts its timer.
    func showConversation(promptId: String?, prompt: String?, replies: [AssistantMessage]) {
        if promptId != conversationPrompt.id || prompt != conversationPrompt.text {
            conversationPrompt = (promptId, prompt)
            recordUserPrompt(prompt)
        }
        let replies = Array(replies.suffix(Self.maxAssistantMessages))
        guard !Self.isSameText(recentAssistantMessages, replies) else { return }
        recentAssistantMessages = replies
        lastActivity = Date()
    }

    /// Replaces what a subagent of such a session, running or finished, shows of its own conversation.
    func showSubagentConversation(id: String, prompt: String?, replies: [AssistantMessage]) {
        let replies = Array(replies.suffix(Self.maxAssistantMessages))
        // Asked on every poll; an unchanged conversation must not redraw the panel.
        func shows(_ subagent: Subagent) -> Bool {
            subagent.prompt == prompt && Self.isSameText(subagent.replies, replies)
        }
        if let subagent = subagents[id], !shows(subagent) {
            subagents[id]?.prompt = prompt
            subagents[id]?.replies = replies
        }
        if let subagent = finishedSubagents[id], !shows(subagent) {
            finishedSubagents[id]?.prompt = prompt
            finishedSubagents[id]?.replies = replies
        }
    }

    private static func isSameText(_ lhs: [AssistantMessage], _ rhs: [AssistantMessage]) -> Bool {
        lhs.elementsEqual(rhs) { $0.id == $1.id && $0.text == $1.text }
    }

    func recordAssistantMessages(_ messages: [AssistantMessage]) {
        recentAssistantMessages.append(contentsOf: messages)
        while recentAssistantMessages.count > Self.maxAssistantMessages {
            recentAssistantMessages.removeFirst()
        }
        lastActivity = Date()
    }

    func clearAssistantMessages() {
        recentAssistantMessages = []
    }

    func clearRecentEvents() {
        recentEvents = []
        finishedSubagents = [:]
    }

    func resetSleepTimer() {
        sleepTimer?.cancel()
        sleepTimer = Task {
            try? await Task.sleep(for: Self.sleepDelay)
            guard !Task.isCancelled else { return }
            updateTask(.sleeping)
        }
    }

    func hasSlept(for duration: TimeInterval, now: Date) -> Bool {
        task == .sleeping && now.timeIntervalSince(lastActivity) >= duration
    }

    func endSession() {
        sleepTimer?.cancel()
        sleepTimer = nil
        webLookups.keys.forEach { stopReading(agentId: $0) }
        isProcessing = false
    }
}

private struct WebLookups {
    var runningToolUseIds: Set<String?>
    let latestStart: ContinuousClock.Instant
    var timer: Task<Void, Never>
}

nonisolated struct PendingQuestionResponseContext: Sendable {
    enum Kind: Sendable {
        case askUserQuestion
        case permissionRequest
    }

    let requestId: String
    let hookEventName: String
    let toolInput: [String: AnyCodable]?
    let permissionSuggestions: [AnyCodable]?
    let kind: Kind
}
