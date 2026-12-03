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
    /// Runs while the task lets the sprite stroll; the island times the stroll on it.
    private(set) var strollClock: StrollClock
    let emotionState = EmotionState()
    var state: NotchiState {
        NotchiState(task: task, emotion: emotionState.currentEmotion, spriteFamily: provider.spriteFamily)
    }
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
    private(set) var subagents: [String: Subagent] = [:]
    @ObservationIgnored private var pendingSubagentSpawns: [PendingSubagentSpawn] = []
    /// Descriptions from Agent results that arrived before their subagent's start event.
    @ObservationIgnored private var subagentDescriptionsById: [String: String] = [:]
    /// Feed labels of finished subagents. Hooks run as separate processes, so a finished
    /// subagent's last tool event can land after its stop; this keeps it from coming back.
    @ObservationIgnored private var finishedSubagentLabels: [String: String] = [:]
    private(set) var currentSpinnerVerb: String
    private(set) var claudeProcessId: Int?
    /// Raw `CLAUDE_CONFIG_DIR` the session ran with; nil for the default Claude account.
    private(set) var claudeConfigDir: String?
    /// The session's Claude config directory on disk; nil when unknown.
    private(set) var claudeConfigDirectory: URL?
    private(set) var devinProcessId: Int?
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
    // Devin's subagent calls never report a start, so only Stop would otherwise drain them.
    static let maxPendingSubagentSpawns = 32
    private static let storedPromptMaxLength = 2000
    private static let maxAssistantMessages = 10
    private static let sleepDelay: Duration = .seconds(300)

    var projectName: String {
        Self.projectName(forDirectory: cwd)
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
    /// Every sprite's fixed spot lies in this span, and a strolling sprite stays inside it.
    static let spriteXPositionBounds: ClosedRange<CGFloat> = xPositionMin...(xPositionMin + xPositionRange)
    private static let xMinSeparation: CGFloat = 0.15
    private static let xCollisionRetries = 10
    private static let xNudgeStep: CGFloat = 0.23

    private static let yOffsetBase: CGFloat = -5.0
    private static let yOffsetRange: UInt = 51
    /// Every sprite's fixed spot lies in this band of offsets from the island's bottom edge.
    static let spriteYOffsetBounds: ClosedRange<CGFloat> = (yOffsetBase - CGFloat(yOffsetRange - 1))...yOffsetBase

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
        // A session starts out idle, free to stroll.
        self.strollClock = StrollClock(runningSince: sessionStartTime)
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
        // Most events leave this as it is (idle and working both stroll); only touch the clock, and so
        // its observers, on a real change.
        if strollClock.isRunning != newTask.strolls {
            strollClock.setRunning(newTask.strolls, at: lastActivity)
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
        let normalizedPrompt = provider == .claude ? prompt.map(Self.strippingPastedContentTags) : prompt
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
        agentId: String? = nil
    ) {
        pendingQuestions = questions
        pendingQuestionResponseContext = responseContext
        pendingQuestionAgentId = agentId
        lastActivity = Date()
    }

    func clearPendingQuestions() {
        pendingQuestions = []
        pendingQuestionResponseContext = nil
        pendingQuestionAgentId = nil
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

    func recordPreToolUse(tool: String?, toolInput: [String: Any]?, toolUseId: String?, agentId: String? = nil) {
        let description = SessionEvent.deriveDescription(tool: tool, toolInput: toolInput)
        let event = SessionEvent(
            timestamp: Date(),
            type: "PreToolUse",
            tool: tool,
            status: .running,
            toolUseId: toolUseId,
            description: description,
            agentId: agentId,
            agentLabel: feedLabel(ofSubagent: agentId)
        )
        recentEvents.append(event)
        trimEvents()
        lastActivity = Date()
    }

    func recordPostToolUse(tool: String?, toolUseId: String?, success: Bool, agentId: String? = nil) {
        if let toolUseId,
           let index = recentEvents.lastIndex(where: { $0.toolUseId == toolUseId && $0.status == .running }) {
            recentEvents[index].status = success ? .success : .error
        } else {
            let event = SessionEvent(
                timestamp: Date(),
                type: "PostToolUse",
                tool: tool,
                status: success ? .success : .error,
                toolUseId: toolUseId,
                description: nil,
                agentId: agentId,
                agentLabel: feedLabel(ofSubagent: agentId)
            )
            recentEvents.append(event)
            trimEvents()
        }
        lastActivity = Date()
    }

    var activeSubagents: [Subagent] {
        subagents.values.sorted { $0.startedAt < $1.startedAt }
    }

    func recordSubagentSpawn(toolUseId: String?, type: String?, description: String?) {
        pendingSubagentSpawns.append(PendingSubagentSpawn(toolUseId: toolUseId, type: type, description: description))
        if pendingSubagentSpawns.count > Self.maxPendingSubagentSpawns {
            pendingSubagentSpawns.removeFirst()
        }
    }

    /// Links a parent's Agent call to the subagent its result names, fixing a label matched by order.
    func linkSubagentSpawn(toolUseId: String?, agentId: String, type: String?, description: String?) {
        if let toolUseId {
            pendingSubagentSpawns.removeAll { $0.toolUseId == toolUseId }
        }
        guard let previousLabel = subagents[agentId]?.label else {
            // The result can beat the start event; a foreground agent's result lands after it ended and is cleared on Stop.
            subagentDescriptionsById[agentId] = description
            return
        }
        if let description { subagents[agentId]?.description = description }
        if let type { subagents[agentId]?.type = type }
        relabelFeedRows(ofSubagent: agentId)
        relabelPendingQuestion(ofSubagent: agentId, previousLabel: previousLabel)
    }

    /// A start event is authoritative, so it also tracks an agent continued under an id that finished before.
    func startSubagent(id: String, type: String?) {
        finishedSubagentLabels.removeValue(forKey: id)
        trackSubagent(id: id, type: type)
    }

    func updateSubagentTask(id: String, type: String?, task: NotchiTask) {
        trackSubagent(id: id, type: type)
        subagents[id]?.task = task
        lastActivity = Date()
    }

    func finishSubagent(id: String) {
        finishedSubagentLabels[id] = subagents.removeValue(forKey: id)?.feedLabel ?? id
        subagentDescriptionsById.removeValue(forKey: id)
    }

    /// Keeps only the subagents the provider still reports running, adding any notchi never saw start.
    func reconcileSubagents(running: [RunningSubagent]) {
        let runningIds = Set(running.map(\.id))
        for (id, subagent) in subagents where !runningIds.contains(id) {
            finishedSubagentLabels[id] = subagent.feedLabel
        }
        subagents = subagents.filter { runningIds.contains($0.key) }
        // The running list can be a moment behind a SubagentStop notchi already handled.
        for reported in running where finishedSubagentLabels[reported.id] == nil {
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
        subagentDescriptionsById = [:]
    }

    func clearSubagents() {
        subagents = [:]
        finishedSubagentLabels = [:]
        clearSubagentSpawns()
    }

    /// Five quiet minutes: drop the subagents, but keep their descriptions so one still running
    /// (say, through one long command) gets its label back on its next event.
    func fallAsleep() {
        updateTask(.sleeping)
        for subagent in subagents.values {
            subagentDescriptionsById[subagent.id] = subagent.description
        }
        subagents = [:]
    }

    private func trackSubagent(id: String, type: String?) {
        guard subagents[id] == nil, finishedSubagentLabels[id] == nil else { return }
        let description = subagentDescriptionsById.removeValue(forKey: id) ?? takePendingSubagentSpawn(type: type)?.description
        subagents[id] = Subagent(id: id, type: type, description: description, task: .working, startedAt: Date())
        lastActivity = Date()
    }

    /// Takes the oldest spawn of the same type, since parallel spawns of one type start in call order;
    /// a spawn that named no type matches whatever default its subagent reports.
    private func takePendingSubagentSpawn(type: String?) -> PendingSubagentSpawn? {
        guard let index = pendingSubagentSpawns.firstIndex(where: { $0.type == type })
            ?? pendingSubagentSpawns.firstIndex(where: { $0.type == nil }) else { return nil }
        return pendingSubagentSpawns.remove(at: index)
    }

    private func feedLabel(ofSubagent agentId: String?) -> String? {
        guard let agentId else { return nil }
        return subagents[agentId]?.feedLabel ?? finishedSubagentLabels[agentId]
    }

    /// A subagent's permission card is headed by its label, so a corrected label moves onto the card too.
    private func relabelPendingQuestion(ofSubagent agentId: String, previousLabel: String) {
        guard pendingQuestionAgentId == agentId, let label = subagents[agentId]?.label else { return }
        pendingQuestions = pendingQuestions.map { question in
            guard question.header == previousLabel else { return question }
            return PendingQuestion(question: question.question, header: label, options: question.options)
        }
    }

    private func relabelFeedRows(ofSubagent agentId: String) {
        let label = feedLabel(ofSubagent: agentId)
        for index in recentEvents.indices where recentEvents[index].agentId == agentId {
            recentEvents[index].agentLabel = label
        }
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
    }

    func resetSleepTimer() {
        sleepTimer?.cancel()
        sleepTimer = Task {
            try? await Task.sleep(for: Self.sleepDelay)
            guard !Task.isCancelled else { return }
            fallAsleep()
        }
    }

    func hasSlept(for duration: TimeInterval, now: Date) -> Bool {
        task == .sleeping && now.timeIntervalSince(lastActivity) >= duration
    }

    func endSession() {
        sleepTimer?.cancel()
        sleepTimer = nil
        isProcessing = false
    }

    private func trimEvents() {
        while recentEvents.count > Self.maxEvents {
            recentEvents.removeFirst()
        }
    }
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
