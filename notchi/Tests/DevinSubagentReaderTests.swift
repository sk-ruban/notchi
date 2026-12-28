import XCTest
@testable import notchi

final class DevinSubagentReaderTests: XCTestCase {
    func testReadsEachSubagentsProgressAndToolCallsFromItsOwnMessages() throws {
        let expectedSubagents = [
            DevinSubagent(id: "finished", isFinished: true, toolUseIds: ["call-1", "call-2"]),
            DevinSubagent(id: "running", isFinished: false, toolUseIds: ["call-3"]),
            DevinSubagent(id: "starting", isFinished: false, toolUseIds: []),
        ]
        let database = try makeDatabase("""
            INSERT INTO message_nodes (session_id, node_id, parent_node_id, chat_message) VALUES
              ('s', 1, NULL, '{"role":"user","content":"Count txt files"}'),
              ('s', 2, 1, '{"role":"assistant","tool_calls":[{"id":"call-1"},{"id":"call-2"}]}'),
              ('s', 3, 2, '{"role":"tool","tool_call_id":"call-1"}'),
              ('s', 4, 3, '{"role":"assistant","content":"2"}'),
              ('s', 5, NULL, '{"role":"user","content":"Count md files"}'),
              ('s', 6, 5, '{"role":"assistant","tool_calls":[{"id":"call-3"}]}'),
              ('s', 7, NULL, '{"role":"user","content":"Count json files"}'),
              ('other', 4, NULL, '{"role":"user","content":"Another session"}');
            INSERT INTO subagent_heads VALUES
              ('s', 'finished', 4, 1000), ('s', 'running', 6, 1000), ('s', 'starting', 7, 1000),
              ('s', 'from-an-earlier-turn', 4, 999), ('other', 'another-sessions', 4, 1000);
            """)

        let subagents = DevinSubagentReader.subagents(
            ofSession: "s",
            activeSince: Date(timeIntervalSince1970: 1000),
            databaseURL: database
        )

        XCTAssertEqual(subagents, expectedSubagents)
    }

    func testFindsNoSubagentsWithoutADatabase() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db")

        XCTAssertTrue(DevinSubagentReader.subagents(ofSession: "s", activeSince: .distantPast, databaseURL: missing).isEmpty)
    }

    private func makeDatabase(_ rows: String) throws -> URL {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("devin-\(UUID().uuidString).db")
        addTeardownBlock { try? FileManager.default.removeItem(at: database) }
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [database.path, """
            CREATE TABLE message_nodes (session_id TEXT, node_id INTEGER, parent_node_id INTEGER, chat_message TEXT);
            CREATE TABLE subagent_heads (session_id TEXT, agent_id TEXT, chain_node_id INTEGER, updated_at INTEGER);
            \(rows)
            """]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0, "precondition: the database was created")
        return database
    }
}
