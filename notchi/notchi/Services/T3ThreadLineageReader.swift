import Foundation

/// T3 Code's local database records which chat started each delegate. Hooks only say so while notchi is
/// running when the delegation happens, so this covers delegates that were already underway.
nonisolated enum T3ThreadLineageReader {
    static let delegatedThreadPrefix = "thread:delegated-task:"
    private static let fieldCount = 3

    static var databaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3/userdata/statev2.sqlite")
    }

    /// The delegation that started `threadId`; nil when it isn't a delegate or the database can't say.
    static func delegation(ofThread threadId: String, databaseURL: URL = databaseURL) -> T3Delegation? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }
        let thread = threadId.replacingOccurrences(of: "'", with: "''")
        // Titles are free text; a line break in one would split the row.
        let query = """
            SELECT json_extract(child.payload_json, '$.lineage.parentThreadId'),
              replace(parent.title, char(10), ' '),
              replace(child.title, char(10), ' ')
            FROM orchestration_v2_projection_threads child
            JOIN orchestration_v2_projection_threads parent
              ON parent.thread_id = json_extract(child.payload_json, '$.lineage.parentThreadId')
            WHERE child.thread_id = '\(thread)'
              AND json_extract(child.payload_json, '$.lineage.relationshipToParent') = 'subagent'
            LIMIT 1;
            """

        guard let row = CodexFileSystem.runSQLite(query: query, databasePath: databaseURL.path, readOnly: true) else {
            return nil
        }
        let fields = row.split(separator: Character(CodexFileSystem.sqliteSeparator), omittingEmptySubsequences: false)
        guard fields.count == fieldCount, !fields[0].isEmpty else { return nil }
        return T3Delegation(
            parentThreadId: String(fields[0]),
            parentName: String(fields[1]),
            title: fields[2].isEmpty ? nil : String(fields[2])
        )
    }

    /// The thread a Codex session runs in; nil when T3 Code didn't start it or the database can't say.
    static func threadId(ofCodexSession sessionId: String, databaseURL: URL = databaseURL) -> String? {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return nil }
        let session = sessionId.replacingOccurrences(of: "'", with: "''")
        let query = """
            SELECT thread_id
            FROM orchestration_v2_projection_provider_threads
            WHERE driver = 'codex'
              AND thread_id IS NOT NULL
              AND json_extract(payload_json, '$.nativeThreadRef.nativeId') = '\(session)'
            ORDER BY updated_at DESC
            LIMIT 1;
            """
        return CodexFileSystem.runSQLite(query: query, databasePath: databaseURL.path, readOnly: true)
    }
}
