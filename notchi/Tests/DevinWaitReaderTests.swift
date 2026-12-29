import XCTest
@testable import notchi

final class DevinWaitReaderTests: XCTestCase {
    func testCallDevinRecordsAsFailedIsDeclined() throws {
        let database = try makeDatabase("('s', 'call', '{\"status\":\"failed\"}')")

        XCTAssertEqual(DevinWaitReader.ending(of: makeWait(), lastCheck: .distantPast, databaseURL: database), .declined)
    }

    func testCallWithoutAFailureIsStillWaiting() throws {
        let rowsByCase = [
            "no row yet": "('s', 'another-call', '{\"status\":\"failed\"}')",
            "another session's call": "('another-session', 'call', '{\"status\":\"failed\"}')",
            "completed, which has its own event": "('s', 'call', '{\"status\":\"completed\"}')",
        ]

        for (name, rows) in rowsByCase {
            let database = try makeDatabase(rows)

            XCTAssertNil(DevinWaitReader.ending(of: makeWait(), lastCheck: .distantPast, databaseURL: database), name)
        }
    }

    func testDatabaseUnchangedSinceTheLastCheckIsNotRead() throws {
        let database = try makeDatabase("('s', 'call', '{\"status\":\"failed\"}')")

        XCTAssertNil(DevinWaitReader.ending(of: makeWait(), lastCheck: .distantFuture, databaseURL: database))
    }

    func testProcessStartedAfterAskingIsApproved() throws {
        let wait = makeWait(askedAt: Date(), approvalProcessId: Int(getpid()))
        try startChildProcess()

        XCTAssertEqual(DevinWaitReader.ending(of: wait, lastCheck: .distantFuture), .approved)
    }

    func testProcessStartedBeforeAskingIsStillWaiting() throws {
        try startChildProcess()
        let askedAfterItStarted = Date().addingTimeInterval(60)
        let wait = makeWait(askedAt: askedAfterItStarted, approvalProcessId: Int(getpid()))

        XCTAssertNil(DevinWaitReader.ending(of: wait, lastCheck: .distantFuture))
    }

    func testProcessStartedDuringAQuestionIsStillWaiting() throws {
        let wait = makeWait(askedAt: Date(), approvalProcessId: nil)
        try startChildProcess()

        XCTAssertNil(DevinWaitReader.ending(of: wait, lastCheck: .distantFuture))
    }

    private func makeWait(askedAt: Date = .distantPast, approvalProcessId: Int? = nil) -> DevinWait {
        DevinWait(sessionId: "s", toolUseId: "call", askedAt: askedAt, approvalProcessId: approvalProcessId)
    }

    private func startChildProcess() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        addTeardownBlock { child.terminate() }
    }

    private func makeDatabase(_ rows: String) throws -> URL {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("devin-wait-\(UUID().uuidString).db")
        addTeardownBlock { try? FileManager.default.removeItem(at: database) }
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = [database.path, """
            CREATE TABLE tool_call_state (session_id TEXT, tool_call_id TEXT, tool_call_update_json TEXT);
            INSERT INTO tool_call_state VALUES \(rows);
            """]
        try sqlite.run()
        sqlite.waitUntilExit()
        XCTAssertEqual(sqlite.terminationStatus, 0, "precondition: the database was created")
        return database
    }
}
