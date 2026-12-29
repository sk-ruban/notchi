import Darwin
import Foundation

/// Something Devin is asking the user: permission for a tool, or a question of its own.
nonisolated struct DevinWait: Equatable, Sendable {
    let sessionId: String
    let toolUseId: String
    let askedAt: Date
    /// Devin's process, when it's asking for permission. It starts the tool once the user approves.
    let approvalProcessId: Int?
}

nonisolated enum DevinWaitEnding: Sendable {
    case approved
    /// Denied, or cancelled with Escape. Devin ends its turn either way.
    case declined
}

/// Devin's hooks report when it starts waiting on the user, but not when the user approves, denies or cancels.
nonisolated enum DevinWaitReader {
    private static let maxChildProcesses = 256
    private static let microsecondsPerSecond = 1_000_000.0

    /// How the wait ended, or nil while it's still open.
    static func ending(
        of wait: DevinWait,
        lastCheck: Date,
        databaseURL: URL = DevinSubagentReader.databaseURL
    ) -> DevinWaitEnding? {
        if let processId = wait.approvalProcessId, hasChild(of: processId, startedAfter: wait.askedAt) {
            return .approved
        }
        // A wait can last hours and each query spawns sqlite3, so only look when Devin wrote something.
        guard wasWritten(databaseURL, since: lastCheck) else { return nil }

        let query = """
            SELECT json_extract(tool_call_update_json, '$.status') FROM tool_call_state
            WHERE session_id = '\(escaped(wait.sessionId))' AND tool_call_id = '\(escaped(wait.toolUseId))';
            """
        let status = CodexFileSystem.runSQLite(query: query, databasePath: databaseURL.path, readOnly: true)
        return status?.trimmingCharacters(in: .whitespacesAndNewlines) == "failed" ? .declined : nil
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    private static func wasWritten(_ databaseURL: URL, since date: Date) -> Bool {
        // Recent writes sit in the write-ahead log until SQLite folds them into the database.
        [databaseURL.path, "\(databaseURL.path)-wal"].contains { path in
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            guard let modified = attributes?[.modificationDate] as? Date else { return false }
            return modified >= date
        }
    }

    private static func hasChild(of processId: Int, startedAfter date: Date) -> Bool {
        var children = [pid_t](repeating: 0, count: maxChildProcesses)
        let count = proc_listchildpids(pid_t(processId), &children, Int32(children.count * MemoryLayout<pid_t>.stride))
        return children.prefix(max(0, Int(count))).contains { child in
            startDate(of: child).map { $0 > date } ?? false
        }
    }

    private static func startDate(of processId: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(processId, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / microsecondsPerSecond)
    }
}
