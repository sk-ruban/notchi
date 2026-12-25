import Foundation

struct ClaudeProviderAdapter: AgentProviderAdapter {
    nonisolated let provider: AgentProvider = .claude
    nonisolated init() {}

    @discardableResult
    nonisolated func installIfNeeded() -> Bool {
        HookInstaller.installIfNeeded()
    }

    nonisolated func uninstall() {
        HookInstaller.uninstall()
    }

    nonisolated func isProviderAvailable() -> Bool {
        HookInstaller.isClaudeAvailable()
    }

    nonisolated func isInstalled() -> Bool {
        HookInstaller.isInstalled()
    }

    nonisolated func configureForLaunch() {
        let claudeConfig = ClaudeConfigDirectoryResolver.resolve()
        ConversationParser.configureClaudeProjectsRootPath(using: claudeConfig)
    }

    nonisolated func normalize(_ envelope: AgentHookEnvelope) -> HookEvent? {
        guard let event = NormalizedAgentEvent.claudeEvent(named: envelope.event) else {
            return nil
        }
        let prompt = UserPromptContentParser.parse(
            envelope.userPrompt,
            reportedHasAttachments: envelope.hasAttachments == true
        )

        return HookEvent(
            provider: provider,
            rawSessionId: envelope.sessionId,
            transcriptPath: envelope.transcriptPath,
            cwd: envelope.cwd,
            event: event,
            status: envelope.status,
            tool: envelope.tool,
            toolInput: envelope.toolInput,
            toolUseId: envelope.toolUseId,
            userPrompt: prompt.text,
            userPromptHasAttachments: prompt.hasAttachments,
            userPromptImageAttachments: prompt.imageAttachments,
            userPromptHasOtherAttachments: prompt.hasOtherAttachments,
            permissionMode: envelope.permissionMode,
            permissionSuggestions: envelope.permissionSuggestions,
            interactive: envelope.interactive,
            claudeProcessId: envelope.claudeProcessId,
            claudeConfigDir: envelope.claudeConfigDir,
            interactionRequestId: HookInteractionRequest.id(for: envelope),
            agentId: envelope.agentId,
            agentType: envelope.agentType,
            spawnedAgentId: envelope.spawnedAgentId,
            runningSubagents: envelope.runningSubagents,
            t3ThreadId: envelope.t3ThreadId,
            rexPaneId: envelope.rexPaneId,
            t3DelegatedThreadId: envelope.t3DelegatedThreadId
        )
    }
}
