import AppKit
import os

/// Scripts another app through AppleScript, which needs the user's permission for each app.
nonisolated enum AppAutomation {
    private static let logger = Logger(subsystem: "com.ruban.notchi", category: "AppAutomation")
    private static let scriptTimeoutSeconds = 2

    /// Shows macOS's permission prompt the first time.
    @MainActor
    static func tell(_ bundleIdentifier: String, to command: String) async {
        guard await isAllowed(bundleIdentifier) else { return }

        // NSAppleScript only runs on the main thread, so the timeout keeps a stuck app from freezing the notch.
        let script = NSAppleScript(source: """
            with timeout of \(scriptTimeoutSeconds) seconds
                tell application id "\(bundleIdentifier)" to \(command)
            end timeout
            """)
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if let error {
            logger.warning("\(bundleIdentifier, privacy: .public) failed a command: \(error, privacy: .public)")
        }
    }

    /// Waits for the user's answer when macOS has to ask.
    @concurrent
    private static func isAllowed(_ bundleIdentifier: String) async -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
        if status != noErr {
            logger.info("Not allowed to control \(bundleIdentifier, privacy: .public): \(status, privacy: .public)")
        }
        return status == noErr
    }
}
