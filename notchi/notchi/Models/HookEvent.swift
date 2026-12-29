import Foundation

enum NormalizedAgentEvent: String, CaseIterable, Codable, Sendable {
    case userPromptSubmitted = "UserPromptSubmit"
    case sessionStarted = "SessionStart"
    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"
    case permissionRequest = "PermissionRequest"
    case preCompact = "PreCompact"
    case stop = "Stop"
    case subagentStarted = "SubagentStart"
    case subagentStop = "SubagentStop"
    case sessionEnded = "SessionEnd"

    nonisolated static func claudeEvent(named rawValue: String) -> Self? {
        switch rawValue {
        // Sent in place of PostToolUse; the event's status says the tool failed.
        case "PostToolUseFailure":
            .postToolUse
        default:
            Self(rawValue: rawValue)
        }
    }

    nonisolated static func codexEvent(named rawValue: String) -> Self? {
        switch rawValue {
        case "SessionStart":
            .sessionStarted
        case "UserPromptSubmit":
            .userPromptSubmitted
        case "Stop":
            .stop
        default:
            nil
        }
    }

    nonisolated static func devinEvent(named rawValue: String) -> Self? {
        switch rawValue {
        case "SessionStart":
            .sessionStarted
        case "UserPromptSubmit":
            .userPromptSubmitted
        case "PreToolUse":
            .preToolUse
        case "PostToolUse":
            .postToolUse
        case "PermissionRequest":
            .permissionRequest
        case "Stop":
            .stop
        case "SessionEnd":
            .sessionEnded
        default:
            nil
        }
    }
}

enum CodexOrigin: String, Codable, Sendable {
    case cli
    case desktop
}

struct AgentHookEnvelope: Decodable, Sendable {
    let provider: AgentProvider
    let sessionId: String
    let transcriptPath: String?
    let cwd: String
    let event: String
    let status: String
    let tool: String?
    let toolInput: [String: AnyCodable]?
    let toolUseId: String?
    let userPrompt: String?
    let permissionMode: String?
    let permissionSuggestions: [AnyCodable]?
    let interactive: Bool?
    let claudeProcessId: Int?
    let claudeConfigDir: String?
    let codexProcessId: Int?
    let codexOrigin: CodexOrigin?
    let devinProcessId: Int?
    let hasAttachments: Bool?
    let lastAssistantMessage: String?
    let agentId: String?
    let agentType: String?
    let spawnedAgentId: String?
    let runningSubagents: [RunningSubagent]?
    let t3ThreadId: String?
    let rexPaneId: String?
    let t3DelegatedThreadId: String?

    enum CodingKeys: String, CodingKey {
        case provider
        case sessionId = "session_id"
        case transcriptPath = "transcript_path"
        case cwd, event, status, tool
        case toolInput = "tool_input"
        case toolUseId = "tool_use_id"
        case userPrompt = "user_prompt"
        case permissionMode = "permission_mode"
        case permissionSuggestions = "permission_suggestions"
        case interactive
        case claudeProcessId = "claude_process_id"
        case claudeConfigDir = "claude_config_dir"
        case codexProcessId = "codex_process_id"
        case codexOrigin = "codex_origin"
        case devinProcessId = "devin_process_id"
        case hasAttachments = "has_attachments"
        case lastAssistantMessage = "last_assistant_message"
        case agentId = "agent_id"
        case agentType = "agent_type"
        case spawnedAgentId = "spawned_agent_id"
        case runningSubagents = "running_subagents"
        case t3ThreadId = "t3_thread_id"
        case rexPaneId = "rex_pane_id"
        case t3DelegatedThreadId = "t3_delegated_thread_id"
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        provider = try container.decodeIfPresent(AgentProvider.self, forKey: .provider) ?? .claude
        sessionId = try container.decode(String.self, forKey: .sessionId)
        transcriptPath = try container.decodeIfPresent(String.self, forKey: .transcriptPath)
        cwd = try container.decode(String.self, forKey: .cwd)
        event = try container.decode(String.self, forKey: .event)
        status = try container.decode(String.self, forKey: .status)
        tool = try container.decodeIfPresent(String.self, forKey: .tool)
        toolInput = try container.decodeIfPresent([String: AnyCodable].self, forKey: .toolInput)
        toolUseId = try container.decodeIfPresent(String.self, forKey: .toolUseId)
        userPrompt = try container.decodeIfPresent(String.self, forKey: .userPrompt)
        permissionMode = try container.decodeIfPresent(String.self, forKey: .permissionMode)
        permissionSuggestions = try container.decodeIfPresent([AnyCodable].self, forKey: .permissionSuggestions)
        interactive = try container.decodeIfPresent(Bool.self, forKey: .interactive)
        claudeProcessId = try container.decodeIfPresent(Int.self, forKey: .claudeProcessId)
        claudeConfigDir = try container.decodeIfPresent(String.self, forKey: .claudeConfigDir)
        codexProcessId = try container.decodeIfPresent(Int.self, forKey: .codexProcessId)
        codexOrigin = try container.decodeIfPresent(CodexOrigin.self, forKey: .codexOrigin)
        devinProcessId = try container.decodeIfPresent(Int.self, forKey: .devinProcessId)
        hasAttachments = try container.decodeIfPresent(Bool.self, forKey: .hasAttachments)
        lastAssistantMessage = try container.decodeIfPresent(String.self, forKey: .lastAssistantMessage)
        agentId = try container.decodeIfPresent(String.self, forKey: .agentId)
        agentType = try container.decodeIfPresent(String.self, forKey: .agentType)
        spawnedAgentId = try container.decodeIfPresent(String.self, forKey: .spawnedAgentId)
        runningSubagents = try container.decodeIfPresent([RunningSubagent].self, forKey: .runningSubagents)
        t3ThreadId = try container.decodeIfPresent(String.self, forKey: .t3ThreadId)
        rexPaneId = try container.decodeIfPresent(String.self, forKey: .rexPaneId)
        t3DelegatedThreadId = try container.decodeIfPresent(String.self, forKey: .t3DelegatedThreadId)
    }
}

nonisolated struct RunningSubagent: Decodable, Equatable, Sendable {
    let id: String
    let agentType: String?
    let description: String?

    enum CodingKeys: String, CodingKey {
        case id
        case agentType = "agent_type"
        case description
    }
}

struct HookEvent: Sendable {
    let provider: AgentProvider
    let sessionKey: ProviderSessionKey
    let transcriptPath: String?
    let cwd: String
    let event: NormalizedAgentEvent
    let status: String
    let tool: String?
    let toolInput: [String: AnyCodable]?
    let toolUseId: String?
    let userPrompt: String?
    let userPromptHasAttachments: Bool
    let userPromptImageAttachments: [UserPromptImageAttachment]
    let userPromptHasOtherAttachments: Bool
    let permissionMode: String?
    let permissionSuggestions: [AnyCodable]?
    let interactive: Bool?
    let claudeProcessId: Int?
    /// Raw `CLAUDE_CONFIG_DIR` the Claude session ran with; nil for the default account.
    let claudeConfigDir: String?
    let codexProcessId: Int?
    let codexOrigin: CodexOrigin?
    let devinProcessId: Int?
    let lastAssistantMessage: String?
    let interactionRequestId: String?
    /// Set when a subagent fired the event; nil for the session's own agent.
    let agentId: String?
    let agentType: String?
    /// The subagent a parent's Agent tool call started, read from that call's result.
    let spawnedAgentId: String?
    /// Subagents still running when the parent stopped; nil when the provider doesn't report them.
    let runningSubagents: [RunningSubagent]?
    /// The T3 Code thread the session runs in; nil outside T3 Code.
    let t3ThreadId: String?
    /// The Rex pane the session runs in; nil outside Rex.
    let rexPaneId: String?
    /// The thread of the delegate a parent's T3 Code delegate call started, read from that call's result.
    let t3DelegatedThreadId: String?
    /// Set when the session runs on Devin's servers and notchi follows it through Devin's API.
    let devinCloudSession: DevinCloudSessionInfo?
    /// Set when the session is a T3 Code thread on another Mac, which notchi follows through T3 Code.
    let t3RemoteThread: T3RemoteThreadInfo?

    nonisolated var sessionId: String {
        sessionKey.stableId
    }

    nonisolated var rawSessionId: String {
        sessionKey.rawSessionId
    }

    nonisolated init(
        provider: AgentProvider = .claude,
        rawSessionId: String,
        transcriptPath: String?,
        cwd: String,
        event: NormalizedAgentEvent,
        status: String,
        tool: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        toolUseId: String? = nil,
        userPrompt: String? = nil,
        userPromptHasAttachments: Bool = false,
        userPromptImageAttachments: [UserPromptImageAttachment] = [],
        userPromptHasOtherAttachments: Bool = false,
        permissionMode: String? = nil,
        permissionSuggestions: [AnyCodable]? = nil,
        interactive: Bool? = nil,
        claudeProcessId: Int? = nil,
        claudeConfigDir: String? = nil,
        codexProcessId: Int? = nil,
        codexOrigin: CodexOrigin? = nil,
        devinProcessId: Int? = nil,
        lastAssistantMessage: String? = nil,
        interactionRequestId: String? = nil,
        agentId: String? = nil,
        agentType: String? = nil,
        spawnedAgentId: String? = nil,
        runningSubagents: [RunningSubagent]? = nil,
        t3ThreadId: String? = nil,
        rexPaneId: String? = nil,
        t3DelegatedThreadId: String? = nil,
        devinCloudSession: DevinCloudSessionInfo? = nil,
        t3RemoteThread: T3RemoteThreadInfo? = nil
    ) {
        self.provider = provider
        self.sessionKey = ProviderSessionKey(provider: provider, rawSessionId: rawSessionId)
        self.transcriptPath = transcriptPath
        self.cwd = cwd
        self.event = event
        self.status = status
        self.tool = tool
        self.toolInput = toolInput
        self.toolUseId = toolUseId
        self.userPrompt = userPrompt
        self.userPromptHasAttachments = userPromptHasAttachments
        self.userPromptImageAttachments = userPromptImageAttachments
        self.userPromptHasOtherAttachments = userPromptHasOtherAttachments
        self.permissionMode = permissionMode
        self.permissionSuggestions = permissionSuggestions
        self.interactive = interactive
        self.claudeProcessId = claudeProcessId
        self.claudeConfigDir = claudeConfigDir
        self.codexProcessId = codexProcessId
        self.codexOrigin = codexOrigin
        self.devinProcessId = devinProcessId
        self.lastAssistantMessage = lastAssistantMessage
        self.interactionRequestId = interactionRequestId
        self.agentId = agentId
        self.agentType = agentType
        self.spawnedAgentId = spawnedAgentId
        self.runningSubagents = runningSubagents
        self.t3ThreadId = t3ThreadId
        self.rexPaneId = rexPaneId
        self.t3DelegatedThreadId = t3DelegatedThreadId
        self.devinCloudSession = devinCloudSession
        self.t3RemoteThread = t3RemoteThread
    }
}

nonisolated struct AnyCodable: Decodable, @unchecked Sendable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            value = array.map { $0.value }
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            value = dict.mapValues { $0.value }
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Cannot decode value"
            )
        }
    }
}
