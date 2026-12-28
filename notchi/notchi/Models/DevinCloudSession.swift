import Foundation

/// A session on Devin's servers, as `GET /v3/organizations/{org}/sessions` lists it.
nonisolated struct DevinCloudSession: Decodable, Equatable, Sendable {
    nonisolated struct PullRequest: Decodable, Equatable, Sendable {
        let url: String
        let state: String?

        enum CodingKeys: String, CodingKey {
            case url = "pr_url"
            case state = "pr_state"
        }
    }

    let id: String
    let status: String
    var statusDetail: String?
    var title: String?
    var parentSessionId: String?
    var pullRequests: [PullRequest]?
    /// Seconds since 1970; moves whenever the session gets a message.
    var updatedAt: Int?
    var createdAt: Int?
    var isArchived: Bool?
    /// The agent mode, e.g. "fusion".
    var mode: String?
    /// Dollars spent so far, not counting child sessions. Devin reports it on Teams plans only, as
    /// spend beyond the plan's quota.
    var onDemandUsage: Double?

    enum CodingKeys: String, CodingKey {
        case id = "session_id"
        case status, title
        case statusDetail = "status_detail"
        case parentSessionId = "parent_session_id"
        case pullRequests = "pull_requests"
        case updatedAt = "updated_at"
        case createdAt = "created_at"
        case isArchived = "is_archived"
        case mode = "devin_mode"
        case onDemandUsage = "on_demand_usage"
    }
}

/// One message of a cloud session's conversation (`GET .../sessions/{id}/messages`).
nonisolated struct DevinCloudMessage: Decodable, Equatable, Sendable {
    static let userSource = "user"

    let id: String
    let source: String
    let text: String
    let createdAt: Int

    enum CodingKeys: String, CodingKey {
        case id = "event_id"
        case source
        case text = "message"
        case createdAt = "created_at"
    }

    var isFromUser: Bool {
        source == Self.userSource
    }
}

/// The newest exchange of a conversation: the last message sent to Devin and what it said since.
nonisolated struct DevinCloudTurn: Equatable, Sendable {
    var prompt: DevinCloudMessage?
    var replies: [DevinCloudMessage] = []

    /// `messages` are in Devin's order and may be only the newest page; without a user message
    /// among them they continue `previous`. Only the newest `maxReplies` are kept, so a long run
    /// without a new prompt doesn't pile up.
    static func latest(
        in messages: [DevinCloudMessage],
        continuing previous: DevinCloudTurn,
        keeping maxReplies: Int
    ) -> DevinCloudTurn {
        if let promptIndex = messages.lastIndex(where: \.isFromUser) {
            return DevinCloudTurn(
                prompt: messages[promptIndex],
                replies: Array(messages[(promptIndex + 1)...].suffix(maxReplies))
            )
        }
        // The page is newer than anything it doesn't repeat, and gives the order of what it does.
        let pageIds = Set(messages.map(\.id))
        let earlierReplies = previous.replies.filter { !pageIds.contains($0.id) }
        return DevinCloudTurn(prompt: previous.prompt, replies: Array((earlierReplies + messages).suffix(maxReplies)))
    }
}

nonisolated enum DevinCloudActivity: Equatable, Sendable {
    case working
    case waitingForUser
}

/// What notchi shows of a cloud session; a session that carries it has no local process or folder.
nonisolated struct DevinCloudSessionInfo: Equatable, Sendable {
    static let providerName = "Devin Cloud"

    let title: String?
    let pullRequest: GitPullRequest?
}

nonisolated extension DevinCloudSession {
    private static let startingStatuses: Set<String> = ["new", "claimed", "resuming"]
    private static let runningStatus = "running"
    private static let userTurnDetails: Set<String> = ["waiting_for_user", "waiting_for_approval", "finished"]
    private static let openPullRequestState = "open"

    /// nil once Devin has suspended or ended the session, or its owner has archived it.
    var activity: DevinCloudActivity? {
        guard isArchived != true else { return nil }
        if Self.startingStatuses.contains(status) {
            return .working
        }
        guard status == Self.runningStatus else { return nil }
        return statusDetail.map(Self.userTurnDetails.contains) == true ? .waitingForUser : .working
    }

    var info: DevinCloudSessionInfo {
        DevinCloudSessionInfo(title: title, pullRequest: shownPullRequest)
    }

    /// The newest pull request still open, else the newest of any state.
    private var shownPullRequest: GitPullRequest? {
        let pullRequests = pullRequests ?? []
        let shown = pullRequests.last { $0.state == Self.openPullRequestState } ?? pullRequests.last
        guard let shown, let number = URL(string: shown.url).flatMap({ Int($0.lastPathComponent) }) else { return nil }
        return GitPullRequest(number: number, url: shown.url)
    }
}
