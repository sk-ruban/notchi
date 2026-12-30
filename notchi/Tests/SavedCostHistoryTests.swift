import XCTest
@testable import notchi

/// How saved spend holds up across trips, updates and failed price downloads, through the real store and scanner.
@MainActor
final class SavedCostHistoryTests: XCTestCase {
    private static let bundledModel = "claude-sonnet-4-6"
    private static let newModel = "claude-missing-from-the-bundled-prices"
    private static let million = 1_000_000
    private static let newModelCostUSDPerMillion = 2.0
    private nonisolated static let modelsDev = Data("""
        {"anthropic":{"models":{
          "claude-missing-from-the-bundled-prices":{"cost":{"input":2,"output":10}},
          "claude-sonnet-4-6":{"cost":{"input":3,"output":15}},
          "claude-opus-4-8":{"cost":{"input":5,"output":25}}
        }}}
        """.utf8)

    private var root = URL(fileURLWithPath: "/")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SavedCostHistory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Travel

    /// A resumed session's log can reach back further than logs that are already deleted.
    func testDayWhoseLogIsGoneKeepsItsSpendAfterATimeZoneChange() async throws {
        let expectedInput = 7
        try writeLog("resumed", [(Self.daysAgo(120), 1), (Self.daysAgo(1), 2)])
        let deletedLog = try writeLog("deleted", [(Self.daysAgo(105), 4)])
        await launch(in: Self.losAngeles).refresh()
        try FileManager.default.removeItem(at: deletedLog)
        let abroad = launch(in: Self.singapore)

        await abroad.refresh()

        XCTAssertEqual(Self.totalInput(abroad), expectedInput)
    }

    func testRequestOnAnotherDateInTheNewTimeZoneIsCountedOnce() async throws {
        let eveningInLosAngeles = try XCTUnwrap(
            Self.losAngeles.date(bySettingHour: 20, minute: 0, second: 0, of: Self.daysAgo(3)))
        try writeLog("evening", [(eveningInLosAngeles, 5)])
        await launch(in: Self.losAngeles).refresh()
        let abroad = launch(in: Self.singapore)

        await abroad.refresh()

        XCTAssertEqual(Self.totalInput(abroad), 5)
    }

    func testRequestMadeAfterTheMoveIsOnTheNewTimeZonesDay() async throws {
        let evening = try XCTUnwrap(Self.losAngeles.date(bySettingHour: 20, minute: 0, second: 0, of: Self.daysAgo(3)))
        let expectedDay = DailyCostReport.dayKey(evening, calendar: Self.singapore)
        try writeLog("before", [(Self.daysAgo(10), 1)])
        await launch(in: Self.losAngeles).refresh()
        try writeLog("after", [(evening, 5)])
        let abroad = launch(in: Self.singapore)

        await abroad.refresh()

        XCTAssertEqual(abroad.buckets[expectedDay]?[Self.bundledModel]?.input, 5)
    }

    // MARK: - Updates

    func testEarlierVersionsCacheFromAnotherTimeZoneIsNotCountedAgain() async throws {
        let evening = try XCTUnwrap(Self.losAngeles.date(bySettingHour: 20, minute: 0, second: 0, of: Self.daysAgo(3)))
        try writeLog("evening", [(evening, 5)])
        let day = DailyCostReport.dayKey(evening, calendar: Self.losAngeles)
        CostUsageCacheStore.save(CostUsageCache(
            version: CostUsageCache.currentVersion, files: [:],
            buckets: [day: [Self.bundledModel: ModelTokenTotals(input: 5, requestCount: 1, pricedCount: 1)]],
            pricingSignature: "prices from before the update", timeZoneIdentifier: "America/Los_Angeles"), to: cacheURL)
        let abroad = launch(in: Self.singapore)

        await abroad.refresh()

        XCTAssertEqual(Self.totalInput(abroad), 5)
    }

    func testSpendLeftOnlyInAnEarlierVersionsCacheIsInTheYearReport() async throws {
        let expectedInput = 900
        let agedOutDay = DailyCostReport.dayKey(Self.daysAgo(40), calendar: .current)
        let earlierCache = CostUsageCache(
            version: CostUsageCache.currentVersion, files: [:],
            buckets: [agedOutDay: [Self.bundledModel: ModelTokenTotals(input: expectedInput, requestCount: 9, pricedCount: 9)]],
            pricingSignature: "prices from before the update", timeZoneIdentifier: TimeZone.current.identifier)
        CostUsageCacheStore.save(earlierCache, to: cacheURL)
        let store = launch()

        await store.refresh()

        XCTAssertEqual(store.report(over: .year)?.windowTokens, expectedInput)
    }

    func testCodexUsageAnEarlierVersionCountedTwiceIsCountedAgain() async throws {
        let yesterday = Self.daysAgo(1)
        let counted = [DailyCostReport.dayKey(yesterday, calendar: .current): ["gpt-5.5": ModelTokenTotals(output: 14, requestCount: 2)]]
        CostUsageCacheStore.save(CostUsageCache(
            version: CostUsageCache.currentVersion, files: [:], buckets: counted, timeZoneIdentifier: TimeZone.current.identifier), to: cacheURL)
        let folder = root.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
            {"timestamp":"\(ISO8601DateFormatter().string(from: yesterday))","type":"event_msg","payload":{"type":"token_count",\
            "info":{"last_token_usage":{"output_tokens":7},"total_token_usage":{"output_tokens":7}}}}

            """.utf8).write(to: folder.appendingPathComponent("session.jsonl"))
        let store = launch(provider: .codex)

        await store.refresh()

        XCTAssertEqual(store.report(over: .month)?.windowTokens, 7)
    }

    // MARK: - Prices

    func testOldDayLeftWithoutAPriceIsPricedOnceALaterLaunchDownloadsIt() async throws {
        try writeLog("old", [(Self.daysAgo(60), Self.million)], model: Self.newModel)
        await launch(prices: { nil }).refresh()
        let online = launch(prices: { Self.modelsDev })

        await online.refresh()

        XCTAssertEqual(Self.totalCostUSD(online), Self.newModelCostUSDPerMillion, accuracy: 1e-9)
    }

    func testFailedPriceDownloadIsRetriedForAnOldDayLeftWithoutAPrice() async throws {
        try writeLog("old", [(Self.daysAgo(60), Self.million)], model: Self.newModel)
        let network = Network()
        let clock = PricingRefreshClock()
        let store = launch(clock: clock, prices: { await network.download() })
        await store.refresh()
        await network.reconnect()
        clock.lastRefresh = Date().addingTimeInterval(-2 * 60 * 60)

        await store.refresh()

        XCTAssertEqual(Self.totalCostUSD(store), Self.newModelCostUSDPerMillion, accuracy: 1e-9)
    }

    func testPricedDayKeepsItsCostWhenALaterLaunchHasNoPriceForIt() async throws {
        try writeLog("recent", [(Self.daysAgo(2), Self.million)], model: Self.newModel)
        await launch(prices: { Self.modelsDev }).refresh()
        let offline = launch(prices: { nil })

        await offline.refresh()

        XCTAssertEqual(Self.totalCostUSD(offline), Self.newModelCostUSDPerMillion, accuracy: 1e-9)
    }

    // MARK: - Devin sessions

    func testWeekShowsASessionThatSpentOnThreeOfItsDaysOnce() async throws {
        let lastWeek = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: Self.daysAgo(7)))
        var ledger = DevinCloudSpendLedger()
        for (offset, dollars) in [(1, 5.0), (2, 8.0), (3, 9.0)] {
            let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: offset, to: lastWeek.start))
            let session = DevinCloudSession(id: "a", status: "running", mode: "fusion", onDemandUsage: dollars)
            ledger.record([session], now: day, calendar: .current, windowDays: 30)
        }
        let recorded = ledger
        let store = launch(provider: .devin, additionalSpend: AdditionalSpend(
            buckets: { recorded.buckets }, sessionCount: { recorded.sessionCount(from: $0, through: $1) }))
        await store.refresh()
        let report = try XCTUnwrap(store.report(over: .year))
        let week = try XCTUnwrap(report.entries.first { $0.requestCount > 0 })

        XCTAssertEqual(CostDashboardView.statItems(report, selected: week, window: .year)[1].value, "1")
    }

    // MARK: - Helpers

    private actor Network {
        private var isConnected = false
        func reconnect() { isConnected = true }
        func download() -> Data? { isConnected ? SavedCostHistoryTests.modelsDev : nil }
    }

    private static let losAngeles = calendar(in: "America/Los_Angeles")
    private static let singapore = calendar(in: "Asia/Singapore")

    private static func calendar(in timeZone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        return calendar
    }

    private static func daysAgo(_ days: Int) -> Date {
        Date().addingTimeInterval(-Double(days) * 24 * 60 * 60)
    }

    private static func totalInput(_ store: CostHistoryStore) -> Int {
        store.buckets.values.flatMap(\.values).reduce(0) { $0 + $1.input }
    }

    private static func totalCostUSD(_ store: CostHistoryStore) -> Double {
        store.buckets.values.flatMap(\.values).reduce(0) { $0 + $1.costUSD }
    }

    private var cacheURL: URL { root.appendingPathComponent("cache.json") }

    /// A new store over the same files, as after a relaunch.
    private func launch(in calendar: Calendar = .current, provider: CostProvider = .claude,
                        clock: PricingRefreshClock = PricingRefreshClock(),
                        additionalSpend: AdditionalSpend? = nil,
                        prices: @escaping @Sendable () async -> Data? = { nil }) -> CostHistoryStore {
        CostHistoryStore(
            calendar: calendar, provider: provider, pricing: PricingCatalog(fallbackBundle: .main, fetchCatalog: prices),
            pricingClock: clock, projectsRoots: [root.appendingPathComponent("projects")], cacheURL: cacheURL,
            historyURL: root.appendingPathComponent("history.json"), additionalSpend: additionalSpend)
    }

    /// One request per entry, last written when the last one was made.
    @discardableResult
    private func writeLog(_ name: String, _ requests: [(date: Date, input: Int)], model: String = bundledModel) throws -> URL {
        let folder = root.appendingPathComponent("projects/p", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = requests.enumerated().map { index, request in
            """
            {"type":"assistant","timestamp":"\(ISO8601DateFormatter().string(from: request.date))","requestId":"\(name)-\(index)",\
            "message":{"id":"m-\(name)-\(index)","model":"\(model)","usage":{"input_tokens":\(request.input),"output_tokens":0,\
            "cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}

            """
        }
        let log = folder.appendingPathComponent("\(name).jsonl")
        try Data(lines.joined().utf8).write(to: log)
        try FileManager.default.setAttributes([.modificationDate: requests.map(\.date).max() ?? Date()], ofItemAtPath: log.path)
        return log
    }
}
