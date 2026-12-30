import XCTest
@testable import notchi

final class T3RemoteSpendTests: XCTestCase {
    private static let owner = "env-mini"
    private static let work = T3RemoteSpend.Folder(provider: .claude, path: "/Users/me/.claude")
    private static let personal = T3RemoteSpend.Folder(provider: .claude, path: "/Users/me/.claude-personal")
    private static let codex = T3RemoteSpend.Folder(provider: .codex, path: "/Users/me/.codex/sessions")
    private static let gregorian = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    private static let model = "claude-opus-5-6"

    // MARK: - Ledger

    func testDaysT3CodeHasForgottenStayOnRecord() {
        let expectedBuckets = buckets(["2026-09-28": 4, "2026-12-28": 9, "2026-12-29": 5])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-09-28": 4, "2026-12-28": 9]), in: &ledger, on: "2026-12-28")

        record(buckets(["2026-12-28": 9, "2026-12-29": 5]), in: &ledger, on: "2026-12-29")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testDaysOlderThanAMonthKeepTheirCountWhenT3CodeCanNoLongerCountThemInFull() {
        // It counts them again from the agents' logs, which Claude Code deletes after a month.
        let expectedBuckets = buckets(["2026-11-20": 9, "2026-11-21": 8, "2026-12-28": 3, "2026-12-29": 1])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-11-20": 9, "2026-11-21": 8, "2026-12-28": 3]), in: &ledger, on: "2026-12-28")

        record(buckets(["2026-11-20": 2, "2026-11-21": 1, "2026-12-28": 3, "2026-12-29": 1]), in: &ledger, on: "2026-12-29")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testDayThatWasLastCountedHalfwayIsCompletedAfterALongBreak() {
        let expectedBuckets = buckets(["2026-11-09": 4, "2026-11-10": 7, "2026-12-29": 1])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-11-09": 4, "2026-11-10": 2]), in: &ledger, on: "2026-11-10")

        record(buckets(["2026-11-09": 4, "2026-11-10": 7, "2026-12-29": 1]), in: &ledger, on: "2026-12-29")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testDayThatWasLastCountedHalfwayStaysWhenT3CodeHasForgottenItSince() {
        let expectedBuckets = buckets(["2026-01-01": 3, "2026-04-20": 2, "2026-05-10": 1])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-01-01": 3]), in: &ledger, on: "2026-01-01")

        record(buckets(["2026-04-20": 2, "2026-05-10": 1]), in: &ledger, on: "2026-05-10")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testDaysSortedAnewAfterATripAreNotCountedTwice() {
        // Late requests move to the next day when T3 Code sorts them into the days of a time zone further east.
        // Days older than a month stay as they were sorted before.
        let expectedBuckets = buckets(["2026-10-01": 5, "2026-12-28": 4, "2026-12-29": 6])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-10-01": 5, "2026-12-28": 9, "2026-12-29": 1]), in: &ledger, on: "2026-12-29")

        record(buckets(["2026-10-01": 3, "2026-10-02": 2, "2026-12-28": 4, "2026-12-29": 6]), in: &ledger, on: "2026-12-29")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testCountThatMissesSomeLogsLowersNoDay() {
        let expectedBuckets = buckets(["2026-12-27": 5, "2026-12-28": 9, "2026-12-29": 3])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-12-27": 5, "2026-12-28": 9]), in: &ledger, on: "2026-12-28")

        record(buckets(["2026-12-27": 1, "2026-12-28": 2, "2026-12-29": 3]), isComplete: false, in: &ledger, on: "2026-12-29")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testFolderT3CodeNeverReadInFullKeepsTheDaysItHasForgotten() {
        let expectedBuckets = buckets(["2026-09-01": 7, "2026-12-29": 5])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-09-01": 7]), isComplete: false, in: &ledger, on: "2026-09-01")

        record(buckets(["2026-12-29": 5]), in: &ledger, on: "2026-12-29")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testFolderT3CodeNoLongerCountsIsLeftOut() {
        let expectedBuckets = buckets(["2026-12-29": 2])
        var ledger = T3RemoteSpendLedger()
        ledger.record(
            spend([Self.work: buckets(["2026-12-29": 2]), Self.personal: buckets(["2026-12-29": 5])]),
            now: Self.noon(on: "2026-12-29"), calendar: Self.gregorian
        )

        ledger.record(spend([Self.work: buckets(["2026-12-29": 2])]), now: Self.noon(on: "2026-12-29"), calendar: Self.gregorian)

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testFolderT3CodeCountsAgainBringsItsForgottenDaysBack() {
        let expectedBuckets = buckets(["2026-09-01": 7, "2026-12-29": 5])
        var ledger = T3RemoteSpendLedger()
        record(buckets(["2026-09-01": 7]), in: &ledger, on: "2026-09-02")
        ledger.record(spend([:]), now: Self.noon(on: "2026-09-03"), calendar: Self.gregorian)

        record(buckets(["2026-12-29": 5]), in: &ledger, on: "2026-12-29")

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    func testDaysAreNamedInTheMacsOwnCalendar() {
        // 2026 is 2569 in the Buddhist calendar, the default in Thailand.
        let expectedBuckets = buckets(["2569-12-29": 2])
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = .gmt
        var ledger = T3RemoteSpendLedger()

        ledger.record(spend([Self.work: buckets(["2026-12-29": 2])]), now: Self.noon(on: "2026-12-29"), calendar: buddhist)

        XCTAssertEqual(ledger.buckets(of: .claude), expectedBuckets)
    }

    // MARK: - Store

    func testAnAccountsSpendIsThatOfItsFolders() async {
        let expectedShared = buckets(["2026-12-29": 2])
        let expectedElsewhere = buckets(["2026-12-29": 5])
        let expectedCodex = buckets(["2026-12-29": 8])
        let store = T3RemoteSpendStore(url: ledgerURL())
        _ = await store.open(owner: Self.owner)
        store.setClaudeAccounts([
            T3RemoteClaudeAccount(agentIds: ["claudeAgent"], folders: [Self.work.path], localAccountKey: "/Users/me/.claude"),
            T3RemoteClaudeAccount(agentIds: ["claudeAgent_personal"], folders: [Self.personal.path]),
        ])

        _ = await store.record(spend([
            Self.work: buckets(["2026-12-29": 2]),
            Self.personal: buckets(["2026-12-29": 5]),
            Self.codex: buckets(["2026-12-29": 8]),
        ]), owner: Self.owner, calendar: Self.gregorian)

        XCTAssertEqual(store.claudeBuckets(sharedWithLocalAccount: "/Users/me/.claude"), expectedShared)
        XCTAssertEqual(store.claudeBuckets(ofAccount: "claudeAgent_personal"), expectedElsewhere)
        XCTAssertEqual(store.codexBuckets, expectedCodex)
    }

    func testSpendAndItsAccountsAreStillThereAfterARelaunch() async {
        let expectedAccounts = [T3RemoteClaudeAccount(agentIds: ["claudeAgent"], name: "Claude Work", folders: [Self.work.path])]
        let expectedBuckets = buckets(["2026-12-29": 2])
        let url = ledgerURL()
        let store = T3RemoteSpendStore(url: url)
        _ = await store.open(owner: Self.owner)
        store.setClaudeAccounts(expectedAccounts)
        _ = await store.record(spend([Self.work: buckets(["2026-12-29": 2])]), owner: Self.owner, calendar: Self.gregorian)

        let relaunched = T3RemoteSpendStore(url: url)

        let accounts = await relaunched.open(owner: Self.owner)
        XCTAssertEqual(accounts, expectedAccounts)
        XCTAssertEqual(relaunched.claudeBuckets(ofAccount: "claudeAgent"), expectedBuckets)
    }

    func testPairingWithAnotherMacStartsOver() async {
        let store = T3RemoteSpendStore(url: ledgerURL())
        _ = await store.open(owner: Self.owner)
        _ = await store.record(spend([Self.codex: buckets(["2026-12-29": 8])]), owner: Self.owner, calendar: Self.gregorian)

        _ = await store.open(owner: "env-studio")

        XCTAssertEqual(store.codexBuckets, [:])
    }

    func testAnswerThatArrivesAfterDisconnectingIsDropped() async {
        let store = T3RemoteSpendStore(url: ledgerURL())
        _ = await store.open(owner: Self.owner)
        store.clear()

        _ = await store.record(spend([Self.codex: buckets(["2026-12-29": 8])]), owner: Self.owner, calendar: Self.gregorian)

        XCTAssertEqual(store.codexBuckets, [:])
    }

    // MARK: - Helpers

    private static func noon(on day: String) -> Date {
        ISO8601Timestamps.date(from: "\(day)T12:00:00Z") ?? .distantPast
    }

    /// Records what T3 Code answered about one folder that day.
    private func record(_ buckets: DayModelBuckets, isComplete: Bool = true, in ledger: inout T3RemoteSpendLedger, on day: String) {
        let spend = T3RemoteSpend(buckets: [Self.work: buckets], incompleteFolders: isComplete ? [] : [Self.work])
        ledger.record(spend, now: Self.noon(on: day), calendar: Self.gregorian)
    }

    private func spend(_ buckets: [T3RemoteSpend.Folder: DayModelBuckets]) -> T3RemoteSpend {
        T3RemoteSpend(buckets: buckets)
    }

    /// Days with this many requests, a dollar each.
    private func buckets(_ requestsByDay: [String: Int]) -> DayModelBuckets {
        requestsByDay.mapValues { requests in
            [Self.model: ModelTokenTotals(costNanos: requests * 1_000_000_000, requestCount: requests, pricedCount: requests)]
        }
    }

    private func ledgerURL() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("T3RemoteSpendTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("t3-code.json")
    }
}
