import Foundation

/// Apple's command line developer tools, which bring the Python every hook script runs on. Without them the
/// hooks install fine but fail on every event, so no session ever shows up.
nonisolated enum DeveloperTools {
    private static let xcodeSelect = "/usr/bin/xcode-select"
    private static let checkTimeout: TimeInterval = 5

    static func hasPython() -> Bool {
        // Running /usr/bin/python3 itself would open Apple's install popup. The clean environment skips a
        // DEVELOPER_DIR that only notchi was launched with.
        let output = runProcessWithTimeout(
            executablePath: xcodeSelect,
            arguments: ["-p"],
            environment: ["PATH": "/usr/bin:/bin"],
            commandTimeout: checkTimeout
        )
        return hasPython(developerDirectory: output)
    }

    /// `developerDirectory` is what `xcode-select -p` printed: empty without the tools, nil when it couldn't be asked.
    static func hasPython(
        developerDirectory: Data?,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> Bool {
        guard let developerDirectory else { return true }
        guard let path = extractAbsolutePath(from: String(decoding: developerDirectory, as: UTF8.self)) else { return false }
        return isExecutable(path + "/usr/bin/python3")
    }

    /// Opens Apple's own installer.
    static func requestInstall() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: xcodeSelect)
        process.arguments = ["--install"]
        try? process.run()
    }
}
