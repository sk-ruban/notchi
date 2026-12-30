import Foundation

/// An agent as T3 Code on another Mac has it set up; only the parts the usage page shows.
nonisolated struct T3RemoteAgent: Decodable, Equatable, Sendable {
    nonisolated struct Account: Decodable, Equatable, Sendable {
        var email: String?
        /// The organization. T3 Code only tells it for an agent with "Show in Usage" on.
        var workspaceId: String?
    }

    nonisolated struct Limits: Equatable, Sendable {
        nonisolated struct Window: Decodable, Equatable, Sendable {
            let label: String
            let usedPercent: Double
            var resetsAt: String?
            var windowDurationMins: Int?
        }

        let checkedAt: String
        let windows: [Window]
    }

    nonisolated struct Continuation: Decodable, Equatable, Sendable {
        let groupKey: String
    }

    let instanceId: String
    let driver: String
    let enabled: Bool
    var displayName: String?
    var auth: Account?
    var usageLimits: Limits?
    var continuation: Continuation?
}

nonisolated extension T3RemoteAgent {
    /// nil for an agent notchi shows no usage of.
    var provider: AgentProvider? {
        AgentProvider(t3AgentKind: driver)
    }

    var signIn: ClaudeSignIn? {
        auth?.email.map { ClaudeSignIn(email: $0, organizationId: auth?.workspaceId) }
    }

    /// Where the agent keeps its settings and sessions on the other Mac, which is what its spend is counted by.
    var folder: T3RemoteSpend.Folder? {
        // Agents that share a folder can continue each other's threads, so T3 Code names their group
        // `claude:home:/Users/me/.claude`.
        let parts = continuation?.groupKey.split(separator: ":", maxSplits: 2).map(String.init) ?? []
        guard parts.count == 3, parts[1] == "home", let provider = CostProvider(rawValue: parts[0]) else { return nil }
        return T3RemoteSpend.Folder(provider: provider, path: parts[2])
    }
}

nonisolated extension AgentProvider {
    /// nil for an agent notchi has no mascot for.
    init?(t3AgentKind kind: some StringProtocol) {
        switch kind {
        case "claudeAgent": self = .claude
        case "codex": self = .codex
        default: return nil
        }
    }
}

nonisolated extension T3RemoteAgent.Limits: Decodable {
    private enum CodingKeys: String, CodingKey {
        case checkedAt, windows
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        checkedAt = try container.decode(String.self, forKey: .checkedAt)
        windows = try container.decode([Attempt<Window>].self, forKey: .windows).compactMap(\.value)
    }
}

nonisolated extension T3RemoteAgent.Limits {
    /// T3 Code re-reads them every five minutes while notchi asks, so older ones missed a turn or two.
    private static let currentFor: TimeInterval = 15 * 60

    func periods(isConnected: Bool, now: Date = Date()) -> [UsagePeriodDisplay] {
        let age = ISO8601Timestamps.date(from: checkedAt).map(now.timeIntervalSince) ?? .infinity
        return windows.compactMap { window in
            let hasReset = window.period.resetDate.map { $0 <= now } ?? false
            return UsageMetrics.periodDisplay(
                title: window.title,
                usage: window.period,
                isStale: !isConnected || hasReset || age > Self.currentFor
            )
        }
    }
}

private nonisolated extension T3RemoteAgent.Limits.Window {
    private static let secondsPerMinute = 60.0

    /// T3 Code names a limit in English; one for a single model has the model's name.
    var title: String {
        switch label {
        case "Session": String(localized: "Session")
        case "Weekly": String(localized: "Weekly")
        case "Monthly spend": String(localized: "Extra usage")
        default: label
        }
    }

    var period: QuotaPeriod {
        QuotaPeriod(
            utilization: usedPercent,
            resetsAt: resetsAt,
            windowLength: windowDurationMins.map { Double($0) * Self.secondsPerMinute }
        )
    }
}
