import XCTest
@testable import notchi

final class DevinCloudSpendTests: XCTestCase {
    private static let windowDays = 30
    private static let twelveFiftyNanos = 12_500_000_000

    func testSessionSeenForTheFirstTimePutsItsWholeSpendOnTheDayItWasCreated() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-22": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        var ledger = DevinCloudSpendLedger()

        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testSpendAddedSinceTheLastLookLandsOnTheDayItIsNoticed() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-22": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: 2_500_000_000, requestCount: 1, pricedCount: 1)],
        ]
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-23")

        record([session("a", dollars: 15, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testSessionAddingSpendTwiceInADayCountsAsOneSession() {
        let expectedToday = ["fusion": ModelTokenTotals(costNanos: 3_500_000_000, requestCount: 1, pricedCount: 1)]
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-23")
        record([session("a", dollars: 15, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        record([session("a", dollars: 16, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets["2026-06-24"], expectedToday)
    }

    func testListingASessionAgainWithTheSameSpendAddsNothing() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-22": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        var ledger = DevinCloudSpendLedger()
        let listed = [session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-22")]
        record(listed, in: &ledger, on: "2026-06-23")

        record(listed, in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testSessionFirstSeenBeforeItSpentPutsItsSpendOnTheDayItSpent() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: 3_000_000_000, requestCount: 1, pricedCount: 1)],
        ]
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 0, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-23")

        record([session("a", dollars: 3, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testParentAndChildSessionsAddUpAsTwoSessions() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: 17_500_000_000, requestCount: 2, pricedCount: 2)],
        ]
        var ledger = DevinCloudSpendLedger()

        record(
            [
                session("parent", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24"),
                session("child", dollars: 5, mode: "fusion", createdOn: "2026-06-24"),
            ],
            in: &ledger,
            on: "2026-06-24"
        )

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testSessionWithoutAModeIsFiledUnderDevin() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["devin": ModelTokenTotals(costNanos: 5_000_000_000, requestCount: 1, pricedCount: 1)],
        ]
        var ledger = DevinCloudSpendLedger()

        record([session("a", dollars: 5, mode: nil, createdOn: "2026-06-24")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testSessionWhoseSpendDevinDoesNotReportIsLeftOut() {
        let expectedBuckets: DayModelBuckets = [:]
        var ledger = DevinCloudSpendLedger()

        record([session("a", dollars: nil, mode: "fusion", createdOn: "2026-06-24")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testSpendOfASessionCreatedBeforeTheWindowIsDropped() {
        let expectedBuckets: DayModelBuckets = [:]
        var ledger = DevinCloudSpendLedger()

        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-05-01")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testSessionNotListedForAWholeWindowIsForgotten() {
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        record([], in: &ledger, on: "2026-08-01")

        XCTAssertEqual(ledger.sessions, [:])
    }

    func testStoreKeepsRecordedSpendOnDisk() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let url = temporaryLedgerURL()
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: DevinCloudSpendStore(url: url))

        let reopened = DevinCloudSpendStore(url: url)

        XCTAssertEqual(reopened.buckets, expectedBuckets)
    }

    func testRoutineSpendWithinAMinuteOfTheLastSaveIsNotWrittenYet() {
        let expectedSavedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let url = temporaryLedgerURL()
        let store = DevinCloudSpendStore(url: url)
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: store)
        record([session("a", dollars: 15, mode: "fusion", createdOn: "2026-06-24")], in: store, secondsLater: 10)
        _ = store.buckets

        let reopened = DevinCloudSpendStore(url: url)

        XCTAssertEqual(reopened.buckets, expectedSavedBuckets)
    }

    func testRoutineSpendIsWrittenOnceAMinuteHasPassedSinceTheLastSave() {
        let expectedSavedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: 15_000_000_000, requestCount: 1, pricedCount: 1)],
        ]
        let url = temporaryLedgerURL()
        let store = DevinCloudSpendStore(url: url)
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: store)
        record([session("a", dollars: 15, mode: "fusion", createdOn: "2026-06-24")], in: store, secondsLater: 60)

        let reopened = DevinCloudSpendStore(url: url)

        XCTAssertEqual(reopened.buckets, expectedSavedBuckets)
    }

    func testSpendNotYetWrittenIsStillShown() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: 15_000_000_000, requestCount: 1, pricedCount: 1)],
        ]
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: store)

        record([session("a", dollars: 15, mode: "fusion", createdOn: "2026-06-24")], in: store, secondsLater: 10)

        XCTAssertEqual(store.buckets, expectedBuckets)
    }

    func testStoreIsBackfilledOnceAListCoveredTheWholeWindow() {
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())

        record([], in: store, coversWholeWindow: true)

        XCTAssertTrue(store.isBackfilled)
    }

    func testStoreStaysUnfilledAfterAListOfTheLastDayOnly() {
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())

        record([], in: store, coversWholeWindow: false)

        XCTAssertFalse(store.isBackfilled)
    }

    func testSkippingTheBackfillMarksTheStoreBackfilled() {
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())

        store.skipBackfill()

        XCTAssertTrue(store.isBackfilled)
    }

    func testClearingTheStoreRemovesItsSpend() {
        let expectedBuckets: DayModelBuckets = [:]
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: store)

        store.clear()

        XCTAssertEqual(store.buckets, expectedBuckets)
    }

    @MainActor
    func testDashboardCountsSessionsWhereSpendHasNoTokens() {
        let expectedTitles = ["Today", "Today's sessions", "30d", "30d sessions", "Top model"]
        let report = cloudReport()

        XCTAssertEqual(CostDashboardView.statItems(report, selected: nil).map(\.title), expectedTitles)
    }

    @MainActor
    func testDashboardShowsCloudSpendAndSessionCounts() {
        let expectedValues = ["$2.50", "1", "$15.00", "2", "Fusion"]
        let report = cloudReport()

        XCTAssertEqual(CostDashboardView.statItems(report, selected: nil).map(\.value), expectedValues)
    }

    @MainActor
    func testDashboardKeepsTokenColumnsWhereSpendHasTokens() {
        let expectedTitles = ["Today", "Today's toks", "30d", "30d toks", "Top model"]
        let buckets: DayModelBuckets = [
            "2026-06-24": ["swe-2": ModelTokenTotals(input: 100, output: 50, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1)],
        ]
        let report = DailyCostReport.make(
            provider: .devin, buckets: buckets,
            windowStart: Self.date("2026-06-20"), today: Self.date("2026-06-24"), calendar: Self.calendar)

        XCTAssertEqual(CostDashboardView.statItems(report, selected: nil).map(\.title), expectedTitles)
    }

    @MainActor
    func testCostStoreAddsCloudSpendToWhatItScans() async {
        let cloudBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let emptyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("DevinCloudSpendScan-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: emptyRoot) }
        let store = CostHistoryStore(
            provider: .devin,
            pricing: PricingCatalog(config: .devin, fallbackBundle: .main, snapshotURL: nil, fetchCatalog: { nil }),
            projectsRoots: [emptyRoot],
            cacheURL: emptyRoot.appendingPathComponent("cache.json"),
            additionalBuckets: { cloudBuckets }
        )

        await store.refresh()

        XCTAssertEqual(store.buckets, cloudBuckets)
    }

    @MainActor
    func testBreakdownRowCountsSessionsWhereSpendHasNoTokens() {
        let expectedDetail = "$15.00 · 2 sessions · Fusion"

        XCTAssertEqual(UsageDetailView.breakdownDetail(cloudReport()), expectedDetail)
    }

    @MainActor
    func testBreakdownRowNamesASingleSessionInTheSingular() {
        let expectedDetail = "$12.50 · 1 session · Fusion"
        let buckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let report = DailyCostReport.make(
            provider: .devin, buckets: buckets,
            windowStart: Self.date("2026-06-20"), today: Self.date("2026-06-24"), calendar: Self.calendar)

        XCTAssertEqual(UsageDetailView.breakdownDetail(report), expectedDetail)
    }

    @MainActor
    func testBreakdownRowKeepsTokensWhereSpendHasTokens() {
        let expectedDetail = "$1.00 · 150 toks · SWE-2"
        let buckets: DayModelBuckets = [
            "2026-06-24": ["swe-2": ModelTokenTotals(input: 100, output: 50, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1)],
        ]
        let report = DailyCostReport.make(
            provider: .devin, buckets: buckets,
            windowStart: Self.date("2026-06-20"), today: Self.date("2026-06-24"), calendar: Self.calendar)

        XCTAssertEqual(UsageDetailView.breakdownDetail(report), expectedDetail)
    }

    private func cloudReport() -> DailyCostReport {
        let buckets: DayModelBuckets = [
            "2026-06-22": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
            "2026-06-24": ["normal": ModelTokenTotals(costNanos: 2_500_000_000, requestCount: 1, pricedCount: 1)],
        ]
        return DailyCostReport.make(
            provider: .devin, buckets: buckets,
            windowStart: Self.date("2026-06-20"), today: Self.date("2026-06-24"), calendar: Self.calendar)
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// Noon UTC on the given day.
    private static func date(_ day: String) -> Date {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: "\(day)T12:00:00Z") ?? .distantPast
    }

    private func session(_ id: String, dollars: Double?, mode: String?, createdOn day: String) -> DevinCloudSession {
        DevinCloudSession(
            id: id,
            status: "running",
            createdAt: Int(Self.date(day).timeIntervalSince1970),
            mode: mode,
            onDemandUsage: dollars
        )
    }

    private func record(_ listed: [DevinCloudSession], in ledger: inout DevinCloudSpendLedger, on day: String) {
        ledger.record(listed, now: Self.date(day), calendar: Self.calendar, windowDays: Self.windowDays)
    }

    private func record(
        _ listed: [DevinCloudSession],
        in store: DevinCloudSpendStore,
        coversWholeWindow: Bool = false,
        secondsLater: TimeInterval = 0
    ) {
        store.record(
            listed,
            coversWholeWindow: coversWholeWindow,
            now: Self.date("2026-06-24").addingTimeInterval(secondsLater),
            calendar: Self.calendar,
            windowDays: Self.windowDays
        )
    }

    private func temporaryLedgerURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DevinCloudSpend-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
