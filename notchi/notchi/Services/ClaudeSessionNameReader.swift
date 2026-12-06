import Foundation

enum ClaudeSessionNameReader {
    // `claude -n` leaves nameSource unset, so skip generated sources instead of requiring "user".
    private nonisolated static let generatedNameSources: Set<String> = ["derived", "auto", "collision"]

    /// Reads from the session's own config directory, or the default one when it's unknown.
    nonisolated static func name(forProcessId processId: Int, sessionId: String, in configDirectory: URL?) -> String? {
        name(
            forProcessId: processId,
            sessionId: sessionId,
            in: configDirectory ?? ClaudeConfigDirectoryResolver.resolve().directoryURL
        )
    }

    nonisolated static func name(forProcessId processId: Int, sessionId: String, in configDirectory: URL) -> String? {
        let url = configDirectory
            .appendingPathComponent("sessions")
            .appendingPathComponent("\(processId).json")
        guard let json = registry(at: url), json["sessionId"] as? String == sessionId else {
            return nil
        }
        return userSetName(in: json)
    }

    /// Finds a session's registry by its id when its process id isn't known yet: a session that was
    /// already running when Notchi launched only reports its process id on its next prompt.
    nonisolated static func name(forSessionId sessionId: String, in configDirectory: URL?) -> String? {
        name(forSessionId: sessionId, in: configDirectory ?? ClaudeConfigDirectoryResolver.resolve().directoryURL)
    }

    nonisolated static func name(forSessionId sessionId: String, in configDirectory: URL) -> String? {
        let directory = configDirectory.appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return nil
        }
        // A crashed process can leave a stale registry with the same session id, so only trust running ones.
        for url in files where url.pathExtension == "json" {
            guard let processId = Int(url.deletingPathExtension().lastPathComponent),
                  NotchiStateMachine.defaultProcessAlive(processId),
                  let json = registry(at: url),
                  json["sessionId"] as? String == sessionId else { continue }
            return userSetName(in: json)
        }
        return nil
    }

    private nonisolated static func registry(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private nonisolated static func userSetName(in json: [String: Any]) -> String? {
        guard !generatedNameSources.contains(json["nameSource"] as? String ?? "") else { return nil }
        return json["name"] as? String
    }
}
