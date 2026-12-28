import Foundation

/// A subagent working inside a session, keyed by the id its provider gave it.
struct Subagent: Identifiable {
    let id: String
    var type: String?
    var description: String?
    var task: NotchiTask
    /// Whether a web lookup shows the reading sprite in place of the working one; `task` stays `.working`.
    var isReading = false
    var startedAt: Date
    var finishedAt: Date?
    /// The parent's Agent call that started it; the subagent's own row replaces that call's in the feed.
    var spawnToolUseId: String?
    var events: [SessionEvent] = []
    /// A Devin cloud subagent is a session of its own, with a conversation in place of tool calls.
    var prompt: String?
    var replies: [AssistantMessage] = []

    var displayedTask: NotchiTask {
        guard finishedAt == nil else { return .idle }
        return task == .working && isReading ? .reading : task
    }

    /// Its type and description, e.g. "Explore · Find auth handlers".
    var label: String {
        let parts = [type, description].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? id : parts.joined(separator: " · ")
    }

    var title: String {
        if let description, !description.isEmpty { return description }
        return label
    }

    /// What it's doing now; once finished, just its type.
    var subtitle: String? {
        guard finishedAt == nil else { return type }
        guard let event = events.last else { return replies.last?.text ?? type }
        return event.description ?? event.tool ?? event.type
    }

    mutating func adopt(_ spawn: SubagentSpawn) {
        type = spawn.type ?? type
        description = spawn.description ?? description
        spawnToolUseId = spawn.toolUseId ?? spawnToolUseId
    }
}

/// A parent's Agent tool call.
struct SubagentSpawn {
    let toolUseId: String?
    let type: String?
    let description: String?
}
