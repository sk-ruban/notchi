import AppKit
import Darwin
import os

/// Focuses the exact Ghostty tab or split an agent runs in, matched by TTY.
nonisolated enum GhosttyTabFocuser {
    struct RunningProcess {
        let parentProcessId: pid_t
        let ttyDevice: dev_t?
    }

    static let bundleIdentifier = "com.mitchellh.ghostty"

    private static let logger = Logger(subsystem: "com.ruban.notchi", category: "GhosttyTabFocuser")
    // Ghostty's scripting code for a terminal's `tty`, which 1.4 added.
    private static let ttyPropertyCode = #"code="Gtty""#
    private static let scriptTimeoutSeconds = 2

    /// Nil when bringing Ghostty forward is enough or all that's possible, so macOS only asks for
    /// permission when it changes where the click lands.
    @MainActor
    static func focusAction(for processId: pid_t, in hostProcessId: pid_t) -> (@MainActor () async -> Void)? {
        guard let app = NSRunningApplication(processIdentifier: hostProcessId),
              app.bundleIdentifier == bundleIdentifier,
              let bundleURL = app.bundleURL,
              exposesTTY(bundleURL: bundleURL),
              let device = ttyToFocus(for: processId, in: hostProcessId, processes: runningProcesses()),
              let name = devname(device, S_IFCHR) else {
            return nil
        }

        let ttyPath = "/dev/" + String(cString: name)
        return { await focusTerminal(ttyPath: ttyPath) }
    }

    static func exposesTTY(bundleURL: URL) -> Bool {
        let definitionURL = bundleURL.appendingPathComponent("Contents/Resources/Ghostty.sdef")
        guard let definition = try? String(contentsOf: definitionURL, encoding: .utf8) else { return false }
        return definition.contains(ttyPropertyCode)
    }

    /// The TTY of the tab or split running a process, or nil when Ghostty has only one open.
    static func ttyToFocus(
        for processId: pid_t,
        in hostProcessId: pid_t,
        processes: [pid_t: RunningProcess]
    ) -> dev_t? {
        // Ghostty starts one process per tab or split, each on its own TTY.
        let openTTYs = Set(processes.values.lazy.filter { $0.parentProcessId == hostProcessId }.compactMap(\.ttyDevice))
        guard openTTYs.count > 1 else { return nil }

        // The tab's own process, not the agent, since the agent may run on a TTY nested inside the tab's.
        var visitedProcessIds = Set<pid_t>()
        var currentProcessId = processId
        while let process = processes[currentProcessId], visitedProcessIds.insert(currentProcessId).inserted {
            if process.parentProcessId == hostProcessId { return process.ttyDevice }
            currentProcessId = process.parentProcessId
        }
        return nil
    }

    // proc_pidinfo hides the TTY of root's processes, and Ghostty starts each tab through root's login.
    private static func runningProcesses() -> [pid_t: RunningProcess] {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&query, UInt32(query.count), nil, &size, nil, 0) == 0 else { return [:] }

        var entries = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&query, UInt32(query.count), &entries, &size, nil, 0) == 0 else { return [:] }

        let noTTY: dev_t = -1
        return Dictionary(
            entries.prefix(size / MemoryLayout<kinfo_proc>.stride).map { entry in
                let device = entry.kp_eproc.e_tdev
                return (entry.kp_proc.p_pid, RunningProcess(
                    parentProcessId: entry.kp_eproc.e_ppid,
                    ttyDevice: device == noTTY ? nil : device
                ))
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    @MainActor
    private static func focusTerminal(ttyPath: String) async {
        guard await isAutomationAllowed() else { return }

        // NSAppleScript only runs on the main thread, so the timeout keeps a stuck Ghostty from freezing the notch.
        let script = NSAppleScript(source: """
            with timeout of \(scriptTimeoutSeconds) seconds
                tell application id "\(bundleIdentifier)" to focus (first terminal whose tty is "\(ttyPath)")
            end timeout
            """)
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if let error {
            logger.warning("Could not focus the Ghostty tab: \(error, privacy: .public)")
        }
    }

    /// Shows macOS's permission prompt the first time, and waits for the answer.
    @concurrent
    private static func isAutomationAllowed() async -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
        if status != noErr {
            logger.info("Not allowed to control Ghostty: \(status, privacy: .public)")
        }
        return status == noErr
    }
}
