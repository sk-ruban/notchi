import XCTest
@testable import notchi

private enum Fixture {
    static let environmentId = "0b9d6f0e-5a55-4c7b-9f0e-0d4a3c1f2b6a"
    static let threadId = "f54ed277-26c9-4c11-a74e-1427f4f247f0"
    static let threadLink = "t3code://threads/0b9d6f0e-5a55-4c7b-9f0e-0d4a3c1f2b6a/f54ed277-26c9-4c11-a74e-1427f4f247f0"
    static let delegateThreadId = "thread:delegated-task:command%3Amcp"
    static let delegateThreadLink = "t3code://threads/0b9d6f0e-5a55-4c7b-9f0e-0d4a3c1f2b6a/thread:delegated-task:command%253Amcp"
    static let codexSessionId = "01a26e48-0030-7770-9ac6-55987410a854"
    static let providerThreadsSchema = """
        CREATE TABLE orchestration_v2_projection_provider_threads
          (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, driver TEXT, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
        """
}

@MainActor
final class T3ThreadOpenerTests: XCTestCase {
    // MARK: - Link

    func testLinkNamesTheMachineAndTheThread() throws {
        let file = try makeEnvironmentIdFile(Fixture.environmentId + "\n")

        XCTAssertEqual(
            T3ThreadOpener.threadURL(threadId: Fixture.threadId, environmentIdURL: file)?.absoluteString,
            Fixture.threadLink
        )
    }

    func testLinkKeepsAPercentSignThatIsPartOfTheThreadId() throws {
        let file = try makeEnvironmentIdFile(Fixture.environmentId)

        XCTAssertEqual(
            T3ThreadOpener.threadURL(threadId: Fixture.delegateThreadId, environmentIdURL: file)?.absoluteString,
            Fixture.delegateThreadLink
        )
    }

    func testLinkToAThreadOnAnotherMacNamesThatMac() {
        XCTAssertEqual(
            T3ThreadOpener.threadURL(threadId: Fixture.threadId, environmentId: Fixture.environmentId)?.absoluteString,
            Fixture.threadLink
        )
    }

    func testThereIsNoLinkWithoutAMachineId() throws {
        let emptyFile = try makeEnvironmentIdFile("\n")

        XCTAssertNil(T3ThreadOpener.threadURL(threadId: Fixture.threadId, environmentIdURL: emptyFile))
        XCTAssertNil(T3ThreadOpener.threadURL(threadId: Fixture.threadId, environmentIdURL: temporaryURL()))
    }

    // MARK: - Which sessions can be opened

    func testClaudeSessionWithoutAThreadHasNoOpenAction() {
        let session = SessionData(sessionId: "claude-session", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(T3ThreadOpener.openAction(for: session))
    }

    // MARK: - Codex lookup

    func testFindsTheThreadOfACodexSession() throws {
        let database = try makeDatabase(rows: """
            ('a', 'other-thread', 'codex', '2026-12-13T08:00:00Z', '{"nativeThreadRef":{"nativeId":"another-session"}}'),
            ('b', '\(Fixture.threadId)', 'codex', '2026-12-12T08:00:00Z', '{"nativeThreadRef":{"nativeId":"\(Fixture.codexSessionId)"}}')
            """)

        XCTAssertEqual(
            T3ThreadLineageReader.threadId(ofCodexSession: Fixture.codexSessionId, databaseURL: database),
            Fixture.threadId
        )
    }

    func testFindsTheLatestThreadWhenACodexSessionHasTwo() throws {
        let database = try makeDatabase(rows: """
            ('a', '\(Fixture.threadId)', 'codex', '2026-12-13T08:00:00Z', '{"nativeThreadRef":{"nativeId":"\(Fixture.codexSessionId)"}}'),
            ('b', 'older-thread', 'codex', '2026-12-12T08:00:00Z', '{"nativeThreadRef":{"nativeId":"\(Fixture.codexSessionId)"}}')
            """)

        XCTAssertEqual(
            T3ThreadLineageReader.threadId(ofCodexSession: Fixture.codexSessionId, databaseURL: database),
            Fixture.threadId
        )
    }

    func testFindsNoThreadForACodexSessionStartedElsewhere() throws {
        let database = try makeDatabase(rows: """
            ('a', '\(Fixture.threadId)', 'codex', '2026-12-13T08:00:00Z', '{"nativeThreadRef":{"nativeId":"another-session"}}')
            """)

        XCTAssertNil(T3ThreadLineageReader.threadId(ofCodexSession: Fixture.codexSessionId, databaseURL: database))
    }

    func testFindsNoCodexThreadWhenT3CodeChangedItsDatabase() throws {
        let database = try makeDatabase(sql: "CREATE TABLE unrelated (id TEXT);")

        XCTAssertNil(T3ThreadLineageReader.threadId(ofCodexSession: Fixture.codexSessionId, databaseURL: database))
    }

    // MARK: - Helpers

    private func temporaryURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("t3-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeEnvironmentIdFile(_ contents: String) throws -> URL {
        let url = temporaryURL()
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeDatabase(rows: String) throws -> URL {
        try makeDatabase(
            sql: "\(Fixture.providerThreadsSchema) INSERT INTO orchestration_v2_projection_provider_threads VALUES \(rows);"
        )
    }

    private func makeDatabase(sql: String) throws -> URL {
        let database = temporaryURL()
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [database.path, sql]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0, "precondition: the database was created")
        return database
    }
}
