import Foundation

/// A subagent working inside a session, keyed by the id its provider gave it.
struct Subagent: Identifiable, Equatable {
    let id: String
    var type: String?
    var description: String?
    var task: NotchiTask
    let startedAt: Date

    /// Names the agent on its permission card, e.g. "Explore · Find auth handlers".
    var label: String {
        let parts = [type, description].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? id : parts.joined(separator: " · ")
    }

    /// Tags its rows in the parent's activity feed, where the type alone can't tell parallel agents apart.
    var feedLabel: String {
        if let description, !description.isEmpty { return description }
        if let type, !type.isEmpty { return type }
        return id
    }
}

/// A parent's Agent tool call whose subagent hasn't reported in yet.
struct PendingSubagentSpawn: Equatable {
    let toolUseId: String?
    let type: String?
    let description: String?
}
