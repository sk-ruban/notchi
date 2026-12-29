import AppKit

/// Opens the exact T3 Code thread an agent runs in, through the app's own thread link.
nonisolated enum T3ThreadOpener {
    static let bundleIdentifier = "com.t3tools.t3code"

    private static var environmentIdURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata/environment-id")
    }

    /// Nil when nothing can say which thread the session is in. The action returns whether a thread was opened.
    @MainActor
    static func openAction(for session: SessionData) -> (@MainActor () async -> Bool)? {
        if let remoteThread = session.t3RemoteThread {
            guard let url = threadURL(threadId: session.rawSessionId, environmentId: remoteThread.environmentId) else { return nil }
            // Unlike a local thread's, this one's app may not be running yet.
            return { openInRunningApp(url) || NSWorkspace.shared.open(url) }
        }

        let threadId = session.t3ThreadId
        // Codex hooks don't see T3 Code's thread, so its database has to say.
        let codexSessionId = session.provider == .codex ? session.rawSessionId : nil
        guard threadId != nil || codexSessionId != nil else { return nil }

        return {
            let url = await Task.detached(priority: .userInitiated) {
                (threadId ?? codexSessionId.flatMap { T3ThreadLineageReader.threadId(ofCodexSession: $0) })
                    .flatMap { threadURL(threadId: $0) }
            }.value
            return url.map(openInRunningApp) ?? false
        }
    }

    /// What T3 Code on this Mac calls itself; nil when it has never run here.
    static func localEnvironmentId(at environmentIdURL: URL = environmentIdURL) -> String? {
        guard let contents = try? String(contentsOf: environmentIdURL, encoding: .utf8) else { return nil }
        let environmentId = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        return environmentId.isEmpty ? nil : environmentId
    }

    static func threadURL(threadId: String, environmentIdURL: URL = environmentIdURL) -> URL? {
        localEnvironmentId(at: environmentIdURL).flatMap { threadURL(threadId: threadId, environmentId: $0) }
    }

    static func threadURL(threadId: String, environmentId: String) -> URL? {
        guard !environmentId.isEmpty, !threadId.isEmpty,
              let encodedEnvironmentId = TerminalJumpService.percentEncodedPathComponent(environmentId),
              let encodedThreadId = TerminalJumpService.percentEncodedPathComponent(threadId) else {
            return nil
        }
        return URL(string: "t3code://threads/\(encodedEnvironmentId)/\(encodedThreadId)")
    }

    /// Targets the copy that is running, since the stable and nightly apps both claim the link scheme.
    @MainActor
    private static func openInRunningApp(_ url: URL) -> Bool {
        guard let appURL = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.bundleURL else {
            return false
        }
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
