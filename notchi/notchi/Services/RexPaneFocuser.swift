import AppKit

/// Focuses the exact Rex pane an agent runs in, through the `rex` command inside the app.
nonisolated enum RexPaneFocuser {
    static let bundleIdentifier = "com.superlogical.rex"

    private static let commandPath = "Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
    private static let commandTimeout: TimeInterval = 2
    private static let sessionUUIDCharacters = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")

    private struct SessionList: Decodable {
        struct Session: Decodable {
            let session_id: String
        }

        let sessions: [Session]
    }

    /// Nil when the pane is unknown or Rex isn't running.
    @MainActor
    static func focusAction(for session: SessionData) -> (@MainActor () async -> Void)? {
        guard let paneId = session.rexPaneId,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first,
              let command = app.bundleURL?.appendingPathComponent(commandPath).path else {
            return nil
        }

        return {
            let sessionUUID = await Task.detached(priority: .userInitiated) {
                focusPane(paneId) { arguments in
                    runProcessWithTimeout(
                        executablePath: command,
                        arguments: arguments + ["--autostart=false"],
                        commandTimeout: commandTimeout
                    )
                }
            }.value
            guard let sessionUUID else { return }
            await AppAutomation.tell(
                bundleIdentifier,
                to: #"show (first session whose id contains "\#(sessionUUID)")"#
            )
        }
    }

    /// Focuses the pane within its Rex session. Returns that session's UUID when Rex may be showing another
    /// one, so macOS only asks for permission when it changes where the click lands.
    static func focusPane(_ paneId: String, runRex: ([String]) -> Data?) -> String? {
        _ = runRex(["block", "focus", paneId])

        let decoder = JSONDecoder()
        guard let sessions = runRex(["ls", "--json"]).flatMap({ try? decoder.decode(SessionList.self, from: $0) }),
              sessions.sessions.count > 1,
              let pane = runRex(["block", "inspect", paneId, "--json"])
                .flatMap({ try? decoder.decode(SessionList.Session.self, from: $0) }) else {
            return nil
        }

        // Goes into a script, so nothing but the "session:<uuid>" id's UUID may pass.
        guard let uuid = pane.session_id.split(separator: ":").last.map(String.init),
              uuid.rangeOfCharacter(from: sessionUUIDCharacters.inverted) == nil else {
            return nil
        }
        return uuid
    }
}
