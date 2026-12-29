import Foundation

/// A thread as T3 Code lists it to its other clients; only the parts notchi shows.
nonisolated struct T3RemoteThread: Decodable, Equatable, Sendable {
    nonisolated struct Lineage: Decodable, Equatable, Sendable {
        var parentThreadId: String?
        var relationshipToParent: String?
        var sideChat: Bool?
        var workflowStep: Bool?
    }

    nonisolated struct PendingRequest: Decodable, Equatable, Sendable {
        let kind: String
        var createdAt: String?
        /// Asks for something no other agent can give, such as a password.
        var userOnly: Bool?
    }

    nonisolated struct BackgroundTask: Decodable, Equatable, Sendable {
        var taskId: String?
        let kind: String
        var description: String?
        var awaited: Bool?
        var needsUserAction: Bool?
    }

    nonisolated struct PullRequest: Decodable, Equatable, Sendable {
        nonisolated struct Snapshot: Decodable, Equatable, Sendable {
            let state: String
        }

        let number: Int
        let url: String
        var source: String?
        var snapshot: Snapshot?
    }

    let id: String
    let title: String
    /// The agent's name in T3 Code's settings: its kind, plus a label for a second copy of it.
    let providerInstanceId: String
    let status: String
    var activityRunStatus: String?
    var activityRunStartedAt: String?
    var activeRunId: String?
    var latestRunRequestedAt: String?
    var latestRunCompletedAt: String?
    var latestRunStopRequested: Bool?
    var latestRunQuiet: Bool?
    /// The last run answered one line of a monitor.
    var latestRunBackgroundWake: Bool?
    var lastError: String?
    var pendingRuntimeRequest: PendingRequest?
    var pendingBackgroundTasks: [BackgroundTask]?
    var runningSubagentCount: Int?
    var branch: String?
    var pullRequests: [PullRequest]?
    var branchPullRequest: PullRequest?
    var lineage: Lineage?
    var archivedAt: String?
    var deletedAt: String?
    var settledOverride: String?
    var snoozedUntil: String?
}

nonisolated enum T3RemoteActivity: Equatable, Sendable {
    case working
    case waitingForUser
    case finished

    var task: NotchiTask {
        switch self {
        case .working: .working
        case .waitingForUser: .waiting
        case .finished: .idle
        }
    }
}

/// What notchi shows of a thread that runs on another Mac; a session that carries it has no local
/// process, transcript or folder.
nonisolated struct T3RemoteThreadInfo: Equatable, Sendable {
    static let appName = "T3 Code"

    /// The T3 Code installation the thread belongs to, which its link names.
    let environmentId: String
    let title: String
    let branch: String?
    let pullRequest: GitPullRequest?
    let workingSince: Date?
}

nonisolated extension T3RemoteThread {
    private static let liveStatuses: Set<String> = ["preparing", "starting", "running", "waiting"]
    private static let queuedStatus = "queued"
    private static let stoppedStatuses: Set<String> = ["interrupted", "cancelled", "rolled_back"]
    private static let failedStatus = "failed"
    private static let subagentRelationship = "subagent"
    private static let settled = "settled"
    /// A provider renewing its own sign-in, which asks nothing of the user.
    private static let signInRenewalRequest = "auth_refresh"
    private static let question = "user_input"
    /// Background work that holds a thread's result back; the agent wakes up when it ends.
    private static let resultHoldingTasks: Set<String> = ["subagent", "background_task"]
    private static let monitor = "monitor"
    private static let pullRequestWatchPrefix = "pull-request-watch:"
    private static let codexSubagentPathPrefix = "/root/"
    private static let openPullRequestState = "open"
    private static let dismissedPullRequestSource = "stack-dismissed"
    private static let webSchemes: Set<String> = ["https", "http"]

    var subagentName: String {
        guard title.hasPrefix(Self.codexSubagentPathPrefix) else { return title }
        return ConversationParser.codexSubagentName(fromPath: title) ?? title
    }

    /// nil for an agent notchi has no mascot for.
    var provider: AgentProvider? {
        // T3 Code names a second copy of an agent `<kind>_<label>`.
        switch providerInstanceId.prefix(while: { $0 != "_" }) {
        case "claudeAgent": .claude
        case "codex": .codex
        default: nil
        }
    }

    var isSubagent: Bool {
        lineage?.relationshipToParent == Self.subagentRelationship
    }

    /// T3 Code keeps side chats and workflow steps inside another thread's view, out of its list.
    var isListed: Bool {
        !isSubagent && lineage?.sideChat != true && lineage?.workflowStep != true
    }

    /// nil once the user has put the thread away, which T3 Code hides from its list too.
    func activity(at now: Date) -> T3RemoteActivity? {
        activity(at: now, needsUser: openRequest != nil || !workForTheUser.isEmpty)
    }

    func activity(at now: Date, needsUser: Bool) -> T3RemoteActivity? {
        guard archivedAt == nil, deletedAt == nil else { return nil }
        if needsUser { return .waitingForUser }
        if let snoozedUntil, let wake = ISO8601Timestamps.date(from: snoozedUntil), wake > now { return nil }
        if isWorking { return .working }
        return settledOverride == Self.settled ? nil : .finished
    }

    /// Whether a subagent needs the user. T3 Code leaves its questions to the agent that started it, and wakes
    /// that agent to answer, so a question is only the user's once that agent has had its turn.
    func needsUser(below ancestors: [T3RemoteThread]) -> Bool {
        if !workForTheUser.isEmpty { return true }
        guard let openRequest else { return false }
        if openRequest.userOnly == true { return true }
        guard openRequest.kind == Self.question else { return hasLiveRun || (runningSubagentCount ?? 0) > 0 }
        guard hasLiveRun, let askedAt = openRequest.createdAt.flatMap(ISO8601Timestamps.date(from:)) else { return false }
        return !ancestors.contains(where: \.hasLiveRun) && ancestors.first?.hadItsTurn(since: askedAt) == true
    }

    /// Background work that only ends once the user has done something, such as opening a sign-in link.
    var workForTheUser: [BackgroundTask] {
        pendingBackgroundTasks?.filter { $0.needsUserAction == true } ?? []
    }

    private var openRequest: PendingRequest? {
        pendingRuntimeRequest?.kind == Self.signInRenewalRequest ? nil : pendingRuntimeRequest
    }

    private var hasLiveRun: Bool {
        activityRunStatus != nil || Self.liveStatuses.contains(status)
    }

    /// Whether its agent has started a run since, or was stopped.
    private func hadItsTurn(since date: Date) -> Bool {
        guard status != Self.queuedStatus else { return false }
        return [latestRunRequestedAt, Self.stoppedStatuses.contains(status) ? latestRunCompletedAt : nil]
            .compactMap { $0.flatMap(ISO8601Timestamps.date(from:)) }
            .contains { $0 >= date }
    }

    private var isWorking: Bool {
        if hasLiveRun || status == Self.queuedStatus { return true }
        guard status != Self.failedStatus else { return false }
        return pendingBackgroundTasks?.contains { $0.awaited == true || Self.resultHoldingTasks.contains($0.kind) } == true
    }

    /// The last run gave the user nothing to look at: they stopped it, it was a check with nothing to report, or
    /// it only answered one line of a monitor that is still running.
    var endedWithoutResult: Bool {
        latestRunStopRequested == true || latestRunQuiet == true || Self.stoppedStatuses.contains(status)
            || latestRunBackgroundWake == true && hasMonitor && status != Self.failedStatus
    }

    /// T3 Code lists the pull requests a thread watches as monitors too, but only wakes the agent when one has news.
    private var hasMonitor: Bool {
        pendingBackgroundTasks?.contains {
            $0.kind == Self.monitor && $0.taskId?.hasPrefix(Self.pullRequestWatchPrefix) != true
        } == true
    }

    /// Why the last run failed; nil when it didn't.
    var failure: String? {
        status == Self.failedStatus ? lastError : nil
    }

    func info(environmentId: String) -> T3RemoteThreadInfo {
        T3RemoteThreadInfo(
            environmentId: environmentId,
            title: title,
            branch: branch,
            pullRequest: shownPullRequest,
            workingSince: activityRunStartedAt.flatMap(ISO8601Timestamps.date(from:))
        )
    }

    /// The newest linked pull request still open, else the newest of any state, else the branch's own unless
    /// the user dismissed that too.
    private var shownPullRequest: GitPullRequest? {
        let dismissed = (pullRequests ?? []).filter { $0.source == Self.dismissedPullRequestSource }
        let linked = (pullRequests ?? []).filter { $0.source != Self.dismissedPullRequestSource }
        let branchOwn = dismissed.contains { $0.url.lowercased() == branchPullRequest?.url.lowercased() } ? nil : branchPullRequest
        let shown = linked.last { $0.snapshot?.state == Self.openPullRequestState } ?? linked.last ?? branchOwn
        // Clicking it opens the link, which for another kind of address could start an app or open a file.
        guard let shown, let scheme = URL(string: shown.url)?.scheme, Self.webSchemes.contains(scheme) else { return nil }
        return GitPullRequest(number: shown.number, url: shown.url)
    }
}
