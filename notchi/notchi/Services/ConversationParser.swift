import CryptoKit
import Foundation

nonisolated struct ParseResult: Sendable {
    let messages: [AssistantMessage]
    let interrupted: Bool
    let events: [ParsedSessionEvent]
    let subagents: [CodexSubagent]
    /// Speed of the newest Claude reply in this chunk; nil when no reply reported one.
    let isFastMode: Bool?
    /// Context the newest main-thread Claude reply was sent with; nil when no reply reported usage.
    let contextTokens: Int?
    /// Largest context among this chunk's main-thread replies, so a compact doesn't hide a bigger window.
    let peakContextTokens: Int?

    init(
        messages: [AssistantMessage],
        interrupted: Bool,
        events: [ParsedSessionEvent] = [],
        subagents: [CodexSubagent] = [],
        isFastMode: Bool? = nil,
        contextTokens: Int? = nil,
        peakContextTokens: Int? = nil
    ) {
        self.messages = messages
        self.interrupted = interrupted
        self.events = events
        self.subagents = subagents
        self.isFastMode = isFastMode
        self.contextTokens = contextTokens
        self.peakContextTokens = peakContextTokens
    }
}

/// A Codex subagent its parent's transcript says has started or been given more to do.
nonisolated struct CodexSubagent: Equatable, Sendable {
    let threadId: String
    let name: String?
}

nonisolated struct ParsedSessionEvent: Sendable {
    let id: String
    let event: NormalizedAgentEvent
    let status: String
    var tool: String? = nil
    var toolInput: [String: AnyCodable]? = nil
    var toolUseId: String? = nil
}

nonisolated private struct CodexToolCall: Sendable {
    let tool: String
    let input: [String: AnyCodable]?
    let requiresApproval: Bool
}

actor ConversationParser {
    static let shared = ConversationParser()
    nonisolated static let defaultClaudeProjectsRootPath = "\(NSHomeDirectory())/.claude/projects"
    private static let claudeProjectsRootPathLock = NSLock()
    nonisolated(unsafe) private static var lockedClaudeProjectsRootPath = defaultClaudeProjectsRootPath
    nonisolated static var claudeProjectsRootPath: String {
        get {
            claudeProjectsRootPathLock.lock()
            defer { claudeProjectsRootPathLock.unlock() }
            return lockedClaudeProjectsRootPath
        }
        set {
            claudeProjectsRootPathLock.lock()
            defer { claudeProjectsRootPathLock.unlock() }
            lockedClaudeProjectsRootPath = newValue
        }
    }

    private var lastFileOffset: [String: UInt64] = [:]
    private var seenMessageIds: [String: Set<String>] = [:]
    private var seenEventIds: [String: Set<String>] = [:]
    private var codexToolCallsById: [String: [String: CodexToolCall]] = [:]
    /// Where a Codex subagent's own records begin; its transcript opens with a copy of its parent's.
    private var codexSubagentHistoryStart: [String: Int] = [:]
    private var extendedWindowSearchedStateKeys: Set<String> = []

    private static let emptyResult = ParseResult(messages: [], interrupted: false, events: [])
    private static let newline = UInt8(ascii: "\n")

    nonisolated static func configureClaudeProjectsRootPath(using claudeConfig: ClaudeConfigDirectoryResolution) {
        claudeProjectsRootPath = claudeConfig.projectsDirectoryURL.path
    }

    nonisolated static func resolvedTranscriptPath(
        for provider: AgentProvider,
        sessionId: String,
        cwd: String,
        transcriptPath: String?
    ) -> String? {
        if let trimmedPath = transcriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedPath.isEmpty {
            return trimmedPath
        }

        guard provider.capabilities.supportsDerivedTranscriptFallback else {
            return nil
        }

        return derivedClaudeTranscriptPath(sessionId: sessionId, cwd: cwd)
    }

    func parseIncremental(sessionKey: ProviderSessionKey, transcriptPath: String) -> ParseResult {
        let stateKey = Self.stateKey(for: sessionKey)

        guard FileManager.default.fileExists(atPath: transcriptPath) else {
            return Self.emptyResult
        }

        guard let fileHandle = FileHandle(forReadingAtPath: transcriptPath) else {
            return Self.emptyResult
        }
        defer { try? fileHandle.close() }

        let fileSize: UInt64
        do {
            fileSize = try fileHandle.seekToEnd()
        } catch {
            return Self.emptyResult
        }

        let isCatchingUp = lastFileOffset[stateKey] == nil
        var currentOffset = lastFileOffset[stateKey] ?? 0

        if fileSize < currentOffset {
            currentOffset = 0
            seenMessageIds[stateKey] = []
            seenEventIds[stateKey] = []
            codexToolCallsById[stateKey] = [:]
        }

        if fileSize == currentOffset {
            return Self.emptyResult
        }

        do {
            try fileHandle.seek(toOffset: currentOffset)
        } catch {
            return Self.emptyResult
        }

        // Writers can flush one JSONL line across several writes, so leave an unterminated tail for the next read.
        guard let newData = try? fileHandle.readToEnd(),
              let lastNewline = newData.lastIndex(of: Self.newline) else {
            return Self.emptyResult
        }
        let completeData = newData[newData.startIndex...lastNewline]
        guard let newContent = String(data: completeData, encoding: .utf8) else {
            return Self.emptyResult
        }

        var messages: [AssistantMessage] = []
        var events: [ParsedSessionEvent] = []
        var subagents: [CodexSubagent] = []
        var interrupted = false
        var isFastMode: Bool?
        var contextTokens: Int?
        var peakContextTokens: Int?
        var seen = seenMessageIds[stateKey] ?? []
        var seenEvents = seenEventIds[stateKey] ?? []
        var codexToolCalls = codexToolCallsById[stateKey] ?? [:]
        let lines = newContent.components(separatedBy: "\n")

        for line in lines where !line.isEmpty {
            switch sessionKey.provider {
            case .claude:
                if !interrupted &&
                    line.contains("\"type\":\"user\"") &&
                    line.contains("\"text\":\"[Request interrupted by user") {
                    interrupted = true
                }

                if let usage = Self.parseClaudeReplyUsage(from: line) {
                    if let speed = usage.speed { isFastMode = speed == "fast" }
                    if let tokens = usage.contextTokens {
                        contextTokens = tokens
                        peakContextTokens = max(peakContextTokens ?? 0, tokens)
                    }
                }

                guard let message = Self.parseClaudeAssistantMessage(from: line) else { continue }
                guard !seen.contains(message.id) else { continue }

                seen.insert(message.id)
                messages.append(message)

            case .codex:
                guard let lineData = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    continue
                }

                if let historyStart = Self.codexSubagentHistoryStart(from: json) {
                    codexSubagentHistoryStart[stateKey] = historyStart
                }
                if let historyStart = codexSubagentHistoryStart[stateKey] {
                    guard let ordinal = json["ordinal"] as? Int, ordinal >= historyStart else { continue }
                    if let event = Self.parseCodexSubagentLifecycle(from: json) {
                        events.append(event)
                    }
                }
                // Catching up on a session notchi never saw start would replay every subagent it ever had.
                if !isCatchingUp || codexSubagentHistoryStart[stateKey] != nil,
                   let subagent = Self.parseCodexSubagentActivity(from: json) {
                    subagents.append(subagent)
                }

                if !interrupted && Self.isCodexTurnAborted(json) {
                    interrupted = true
                }

                if let message = Self.parseCodexAssistantMessage(from: json, originalLine: line),
                   !seen.contains(message.id) {
                    seen.insert(message.id)
                    messages.append(message)
                }

                let parsedEvents = Self.parseCodexSessionEvents(from: json, toolCallsById: &codexToolCalls)
                for event in parsedEvents where !seenEvents.contains(event.id) {
                    seenEvents.insert(event.id)
                    events.append(event)
                }

            case .devin:
                continue
            }
        }

        lastFileOffset[stateKey] = currentOffset + UInt64(completeData.count)
        seenMessageIds[stateKey] = seen
        seenEventIds[stateKey] = seenEvents
        codexToolCallsById[stateKey] = codexToolCalls

        return ParseResult(
            messages: messages,
            interrupted: interrupted,
            events: events,
            subagents: subagents,
            isFastMode: isFastMode,
            contextTokens: contextTokens,
            peakContextTokens: peakContextTokens
        )
    }

    func resetState(for sessionKey: ProviderSessionKey) {
        let stateKey = Self.stateKey(for: sessionKey)
        lastFileOffset.removeValue(forKey: stateKey)
        seenMessageIds.removeValue(forKey: stateKey)
        seenEventIds.removeValue(forKey: stateKey)
        codexToolCallsById.removeValue(forKey: stateKey)
        codexSubagentHistoryStart.removeValue(forKey: stateKey)
        extendedWindowSearchedStateKeys.remove(stateKey)
    }

    // Enough to reach the latest reply behind a few large tool results without reading whole transcripts.
    private static let positionMarkTailBytes: UInt64 = 256 * 1024
    private static let extendedWindowSearchChunkBytes: UInt64 = 1024 * 1024

    /// Skips the existing transcript, but reports the latest Claude reply's usage so state it carries
    /// (like fast mode) is known before the next reply arrives.
    @discardableResult
    func markCurrentPosition(sessionKey: ProviderSessionKey, transcriptPath: String) -> ParseResult {
        let stateKey = Self.stateKey(for: sessionKey)

        guard let fileHandle = FileHandle(forReadingAtPath: transcriptPath) else {
            lastFileOffset[stateKey] = 0
            seenMessageIds[stateKey] = []
            seenEventIds[stateKey] = []
            codexToolCallsById[stateKey] = [:]
            return Self.emptyResult
        }
        defer { try? fileHandle.close() }

        let fileSize = (try? fileHandle.seekToEnd()) ?? 0
        lastFileOffset[stateKey] = fileSize
        seenMessageIds[stateKey] = []
        seenEventIds[stateKey] = []
        codexToolCallsById[stateKey] = [:]

        guard sessionKey.provider == .claude else { return Self.emptyResult }
        let tailStart = fileSize > Self.positionMarkTailBytes ? fileSize - Self.positionMarkTailBytes : 0
        guard (try? fileHandle.seek(toOffset: tailStart)) != nil,
              let tail = try? fileHandle.readToEnd(),
              let tailContent = String(data: tail, encoding: .utf8) else {
            return Self.emptyResult
        }

        // A cut-off first line fails to parse and is skipped.
        var isFastMode: Bool?
        var contextTokens: Int?
        var peakContextTokens: Int?
        for line in tailContent.components(separatedBy: "\n") where !line.isEmpty {
            guard let usage = Self.parseClaudeReplyUsage(from: line) else { continue }
            if let speed = usage.speed { isFastMode = speed == "fast" }
            if let tokens = usage.contextTokens {
                contextTokens = tokens
                peakContextTokens = max(peakContextTokens ?? 0, tokens)
            }
        }
        // A compact can leave the reply that proved a 1M window outside the tail, so look once per session.
        if (peakContextTokens ?? 0) <= SessionData.standardContextWindow,
           extendedWindowSearchedStateKeys.insert(stateKey).inserted,
           let extended = Self.firstContextTokens(
               in: fileHandle,
               upTo: fileSize,
               above: SessionData.standardContextWindow
           ) {
            peakContextTokens = extended
        }

        return ParseResult(
            messages: [],
            interrupted: false,
            isFastMode: isFastMode,
            contextTokens: contextTokens,
            peakContextTokens: peakContextTokens
        )
    }

    /// Streams the transcript from the start and stops at the first main-thread reply above `threshold`.
    private static func firstContextTokens(in fileHandle: FileHandle, upTo end: UInt64, above threshold: Int) -> Int? {
        guard (try? fileHandle.seek(toOffset: 0)) != nil else { return nil }
        let newline = UInt8(ascii: "\n")
        var remaining = end
        var pending = Data()
        while remaining > 0 {
            let count = Int(min(remaining, extendedWindowSearchChunkBytes))
            guard let chunk = try? fileHandle.read(upToCount: count), !chunk.isEmpty else { return nil }
            remaining -= UInt64(chunk.count)
            pending.append(chunk)

            var lineStart = pending.startIndex
            while let lineEnd = pending[lineStart...].firstIndex(of: newline) {
                let line = String(decoding: pending[lineStart..<lineEnd], as: UTF8.self)
                if let tokens = parseClaudeReplyUsage(from: line)?.contextTokens, tokens > threshold {
                    return tokens
                }
                lineStart = pending.index(after: lineEnd)
            }
            pending = Data(pending[lineStart...])
        }
        return nil
    }

    private static func parseClaudeReplyUsage(from line: String) -> (speed: String?, contextTokens: Int?)? {
        guard line.contains("\"type\":\"assistant\""),
              line.contains("\"usage\""),
              let lineData = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else {
            return nil
        }
        // Subagent replies run in their own context, so they say nothing about the session's.
        let isMainThread = json["isSidechain"] as? Bool != true && message["model"] as? String != "<synthetic>"
        let promptKeys = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
        let promptTokens = promptKeys.compactMap { (usage[$0] as? NSNumber)?.intValue }
        let contextTokens = isMainThread && !promptTokens.isEmpty ? promptTokens.reduce(0, +) : nil
        return (usage["speed"] as? String, contextTokens)
    }

    private static func parseClaudeAssistantMessage(from line: String) -> AssistantMessage? {
        guard line.contains("\"type\":\"assistant\""),
              let lineData = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let type = json["type"] as? String,
              type == "assistant",
              let uuid = json["uuid"] as? String else {
            return nil
        }

        if json["isMeta"] as? Bool == true {
            return nil
        }

        guard let messageDict = json["message"] as? [String: Any] else {
            return nil
        }

        if messageDict["model"] as? String == "<synthetic>" {
            return nil
        }

        let timestamp = parseTimestamp(from: json["timestamp"] as? String)
        let fullText = extractClaudeText(from: messageDict)
        guard !fullText.isEmpty else { return nil }

        return AssistantMessage(id: uuid, text: fullText, timestamp: timestamp)
    }

    private static func parseCodexAssistantMessage(from json: [String: Any], originalLine: String) -> AssistantMessage? {
        guard let type = json["type"] as? String,
              type == "response_item",
              let payload = json["payload"] as? [String: Any],
              payload["type"] as? String == "message",
              payload["role"] as? String == "assistant" else {
            return nil
        }

        let timestampString = json["timestamp"] as? String
        let timestamp = parseTimestamp(from: timestampString)
        let phase = payload["phase"] as? String ?? "assistant"

        guard let contentBlocks = payload["content"] as? [[String: Any]] else {
            return nil
        }

        let textParts = contentBlocks.compactMap { block -> String? in
            guard let blockType = block["type"] as? String else { return nil }
            guard blockType == "output_text" || blockType == "text" else { return nil }
            return block["text"] as? String
        }

        let fullText = textParts.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return nil }

        let identifier = "\(phase)-\(timestampString ?? "unknown")-\(stableContentDigest(for: originalLine))"
        return AssistantMessage(id: identifier, text: fullText, timestamp: timestamp)
    }

    private static func isCodexTurnAborted(_ json: [String: Any]) -> Bool {
        guard json["type"] as? String == "event_msg",
              let payload = json["payload"] as? [String: Any] else {
            return false
        }

        return payload["type"] as? String == "turn_aborted"
    }

    private static func codexSubagentHistoryStart(from json: [String: Any]) -> Int? {
        // The copied history has its parent's session_meta too; only the first record is the subagent's.
        guard json["type"] as? String == "session_meta", json["ordinal"] as? Int == 0 else { return nil }
        return (json["payload"] as? [String: Any])?["subagent_history_start_ordinal"] as? Int
    }

    /// A subagent's turn starting or ending, from its own transcript.
    private static func parseCodexSubagentLifecycle(from json: [String: Any]) -> ParsedSessionEvent? {
        guard json["type"] as? String == "event_msg",
              let payload = json["payload"] as? [String: Any] else { return nil }

        let event: NormalizedAgentEvent
        switch payload["type"] as? String {
        case "task_started": event = .subagentStarted
        case "task_complete", "turn_aborted": event = .subagentStop
        default: return nil
        }
        return ParsedSessionEvent(
            id: "\(event.rawValue)-\(payload["turn_id"] as? String ?? "")",
            event: event,
            status: "processing"
        )
    }

    private static func parseCodexSubagentActivity(from json: [String: Any]) -> CodexSubagent? {
        guard let payload = json["payload"] as? [String: Any],
              payload["type"] as? String == "item_completed",
              let item = payload["item"] as? [String: Any],
              item["type"] as? String == "SubAgentActivity",
              let kind = item["kind"] as? String, ["started", "interacted"].contains(kind),
              let threadId = item["agent_thread_id"] as? String else {
            return nil
        }

        return CodexSubagent(threadId: threadId, name: (item["agent_path"] as? String).flatMap(codexSubagentName(fromPath:)))
    }

    /// Codex names subagents by path, e.g. "/root/count_txt".
    nonisolated static func codexSubagentName(fromPath path: String) -> String? {
        path.split(separator: "/").last
            .map { $0.replacingOccurrences(of: "_", with: " ") }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    /// Finds a thread's transcript in the same sessions folder as `transcriptPath`. Codex files transcripts
    /// by the day they were created, which the thread's id (a UUIDv7) starts with.
    nonisolated static func codexTranscriptPath(threadId: String, inSessionsOf transcriptPath: String) -> String? {
        guard let milliseconds = UInt64(threadId.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) else {
            return nil
        }
        let created = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day],
            from: Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        )
        guard let year = created.year, let month = created.month, let day = created.day else { return nil }

        // sessions/<year>/<month>/<day>/<transcript>
        var sessionsFolder = URL(fileURLWithPath: transcriptPath)
        for _ in 0..<4 {
            sessionsFolder.deleteLastPathComponent()
        }
        let dayFolder = sessionsFolder.appendingPathComponent(String(format: "%04d/%02d/%02d", year, month, day))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dayFolder.path)) ?? []
        return files.first { $0.hasSuffix("-\(threadId).jsonl") }.map { dayFolder.appendingPathComponent($0).path }
    }

    private static func parseCodexSessionEvents(
        from json: [String: Any],
        toolCallsById: inout [String: CodexToolCall]
    ) -> [ParsedSessionEvent] {
        guard let type = json["type"] as? String,
              type == "response_item",
              let payload = json["payload"] as? [String: Any],
              let payloadType = payload["type"] as? String else {
            return []
        }

        switch payloadType {
        case "function_call", "custom_tool_call":
            guard let callID = payload["call_id"] as? String,
                  let toolCall = parseCodexToolCall(from: payload) else {
                return []
            }

            toolCallsById[callID] = toolCall
            var events = [
                ParsedSessionEvent(
                    id: "tool-start-\(callID)",
                    event: .preToolUse,
                    status: "running_tool",
                    tool: toolCall.tool,
                    toolInput: toolCall.input,
                    toolUseId: callID
                ),
            ]
            if toolCall.requiresApproval {
                events.append(ParsedSessionEvent(
                    id: "permission-request-\(callID)",
                    event: .permissionRequest,
                    status: "waiting_for_input",
                    tool: toolCall.tool,
                    toolInput: toolCall.input,
                    toolUseId: callID
                ))
            }
            return events

        case "function_call_output", "custom_tool_call_output":
            guard let callID = payload["call_id"] as? String,
                  let toolCall = toolCallsById.removeValue(forKey: callID) else {
                return []
            }

            let output = codexToolOutputText(payload["output"])
            return [ParsedSessionEvent(
                id: "tool-end-\(callID)",
                event: .postToolUse,
                status: isSuccessfulCodexToolOutput(output) ? "processing" : "error",
                tool: toolCall.tool,
                toolInput: nil,
                toolUseId: callID
            )]

        default:
            return []
        }
    }

    private static func parseCodexToolCall(from payload: [String: Any]) -> CodexToolCall? {
        guard let name = payload["name"] as? String else { return nil }

        switch name {
        case "exec_command":
            let arguments = parseCodexExecArguments(from: payload["arguments"] as? String)
            var input: [String: AnyCodable] = [:]
            if let command = arguments?["cmd"] as? String {
                input["command"] = AnyCodable(command)
            }
            if let justification = arguments?["justification"] as? String {
                input["justification"] = AnyCodable(justification)
            }
            return CodexToolCall(
                tool: "Bash",
                input: input.isEmpty ? nil : input,
                requiresApproval: arguments?["sandbox_permissions"] as? String == "require_escalated"
            )

        // Newer Codex versions run commands from a short script: `tools.exec_command({cmd:"ls"})`.
        case "exec":
            guard let script = payload["input"] as? String, script.contains("tools.exec_command") else { return nil }
            let arguments = codexScriptArguments(in: script)
            let input = ["command": arguments["cmd"], "justification": arguments["justification"]]
                .compactMapValues { $0.map { AnyCodable($0) } }
            return CodexToolCall(
                tool: "Bash",
                input: input.isEmpty ? nil : input,
                requiresApproval: arguments["sandbox_permissions"] == "require_escalated"
            )

        default:
            return nil
        }
    }

    /// The string arguments in a Codex script, keeping the first of each name. Matching every string whole
    /// keeps text inside a command from being read as an argument.
    private static func codexScriptArguments(in script: String) -> [String: String] {
        let string = #/
            (?: ["']? (?<name> \w+ ) ["']? \s* : \s* )?
            (?<literal>
                "  [^"\\\n]* (?: \\. [^"\\\n]* )* "
              | '  [^'\\\n]* (?: \\. [^'\\\n]* )* '
              | `  [^`\\]*   (?: \\. [^`\\]*   )* `
            )
        /#.dotMatchesNewlines()

        return script.matches(of: string).reduce(into: [:]) { arguments, match in
            guard let name = match.output.name.map(String.init), arguments[name] == nil else { return }
            arguments[name] = unescapedScriptString(match.output.literal)
        }
    }

    private static func unescapedScriptString(_ literal: Substring) -> String {
        if let decoded = try? JSONSerialization.jsonObject(with: Data(literal.utf8), options: .fragmentsAllowed) as? String {
            return decoded
        }

        // Only double-quoted strings can be JSON.
        return String(literal.dropFirst().dropLast()).replacing(#/\\(.)/#.dotMatchesNewlines()) { match in
            switch match.output.1 {
            case "n": "\n"
            case "t": "\t"
            default: String(match.output.1)
            }
        }
    }

    /// Function calls output plain text; scripts output a list of text parts.
    private static func codexToolOutputText(_ output: Any?) -> String {
        if let parts = output as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return output as? String ?? ""
    }

    private static func parseCodexExecArguments(from arguments: String?) -> [String: Any]? {
        guard let arguments,
              let data = arguments.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        return json
    }

    private static func isSuccessfulCodexToolOutput(_ output: String) -> Bool {
        if output.hasPrefix("Script failed") || output.hasPrefix("aborted") {
            return false
        }

        if let match = output.firstMatch(of: /Process exited with code (\d+)/) {
            return match.1 == "0"
        }

        if output.localizedCaseInsensitiveContains("rejected by user") ||
            output.localizedCaseInsensitiveContains("permission denied") {
            return false
        }

        return !output.contains("Process exited with signal")
    }

    private static func extractClaudeText(from messageDict: [String: Any]) -> String {
        var textParts: [String] = []

        if let content = messageDict["content"] as? String {
            if !content.hasPrefix("<command-name>") &&
                !content.hasPrefix("[Request interrupted") {
                textParts.append(content)
            }
        } else if let contentArray = messageDict["content"] as? [[String: Any]] {
            for block in contentArray {
                guard let blockType = block["type"] as? String else { continue }

                if blockType == "text", let text = block["text"] as? String,
                   !text.hasPrefix("[Request interrupted") {
                    textParts.append(text)
                }
            }
        }

        return textParts.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseTimestamp(from timestampString: String?) -> Date {
        guard let timestampString else { return Date() }
        return ISO8601Timestamps.date(from: timestampString) ?? Date()
    }

    private static func stableContentDigest(for line: String) -> String {
        // WHY: Swift's hashValue is seeded per process, so dedupe IDs would change
        // across app restarts; a short SHA256 prefix keeps them deterministic.
        let digest = SHA256.hash(data: Data(line.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func derivedClaudeTranscriptPath(sessionId: String, cwd: String) -> String {
        let projectDir = cwd.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
        return "\(claudeProjectsRootPath)/\(projectDir)/\(sessionId).jsonl"
    }

    private static func stateKey(for sessionKey: ProviderSessionKey) -> String {
        sessionKey.stableId
    }
}
