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

    func testSpendStaysOnRecordAfterItsSessionIsForgotten() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-22": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        record([], in: &ledger, on: "2026-08-01")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testForgottenSessionListedAgainDoesNotAddItsSpendTwice() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-22": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let listed = [session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-22")]
        var ledger = DevinCloudSpendLedger()
        record(listed, in: &ledger, on: "2026-06-24")
        record([], in: &ledger, on: "2026-08-01")

        record(listed, in: &ledger, on: "2026-08-02")

        XCTAssertEqual(ledger.buckets, expectedBuckets)
    }

    func testForgottenSessionCountsOnceInALongerWindow() {
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-22")
        record([session("a", dollars: 9, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-23")

        record([], in: &ledger, on: "2026-08-01")

        XCTAssertEqual(ledger.sessionCount(from: "2026-05-04", through: "2026-08-01"), 1)
    }

    func testSessionSpendingInTwoWeeksCountsInBoth() {
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 5, mode: "fusion", createdOn: "2026-06-18")], in: &ledger, on: "2026-06-18")

        record([session("a", dollars: 9, mode: "fusion", createdOn: "2026-06-18")], in: &ledger, on: "2026-06-23")

        XCTAssertEqual([ledger.sessionCount(from: "2026-06-14", through: "2026-06-20"),
                        ledger.sessionCount(from: "2026-06-21", through: "2026-06-27")], [1, 1])
    }

    func testSessionFromALedgerSavedBeforeSpendDaysWereCountedStillCountsOnce() throws {
        let url = temporaryLedgerURL()
        let earlierFormat = """
        {"version":1,"buckets":{},\
        "sessions":{"a":{"spendNanos":5000000000,"lastSeenDay":"2026-06-22","lastSpendDay":"2026-06-22"}}}
        """
        try Data(earlierFormat.utf8).write(to: url)
        let store = DevinCloudSpendStore(url: url)

        record([session("a", dollars: 9, mode: "fusion", createdOn: "2026-06-22")], in: store)

        XCTAssertEqual(store.sessionCount(from: "2026-06-01", through: "2026-06-30"), 1)
    }

    func testEarlierWeekOfALedgerSavedBeforeSpendDaysWereCountedIncludesASessionThatSpentAgainLater() throws {
        let url = temporaryLedgerURL()
        let spend = #"{"fusion":{"input":0,"cacheRead":0,"cacheCreation":0,"cacheCreation1h":0,"output":0,"costNanos":5,"requestCount":1,"pricedCount":1}}"#
        let earlierFormat = """
        {"version":1,"buckets":{"2026-06-18":\(spend),"2026-06-23":\(spend)},\
        "sessions":{"a":{"spendNanos":10,"lastSeenDay":"2026-06-23","lastSpendDay":"2026-06-23"}}}
        """
        try Data(earlierFormat.utf8).write(to: url)

        XCTAssertEqual(DevinCloudSpendStore(url: url).sessionCount(from: "2026-06-14", through: "2026-06-20"), 1)
    }

    func testUnreadableLedgerIsSetAsideInsteadOfOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DevinCloudSpend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger.json")
        let unreadable = Data("not a ledger".utf8)
        try unreadable.write(to: url)

        record([session("a", dollars: 5, mode: "fusion", createdOn: "2026-06-24")], in: DevinCloudSpendStore(url: url))

        let setAside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != url.lastPathComponent }
        XCTAssertEqual(try setAside.map { try Data(contentsOf: $0) }, [unreadable])
    }

    func testLedgerSavedBeforeForgottenSessionsWereCountedKeepsItsSpend() throws {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let url = temporaryLedgerURL()
        let earlierFormat = """
        {"version":1,"sessions":{},"buckets":{"2026-06-24":{"fusion":{"input":0,"cacheRead":0,"cacheCreation":0,\
        "cacheCreation1h":0,"output":0,"costNanos":\(Self.twelveFiftyNanos),"requestCount":1,"pricedCount":1}}}}
        """
        try Data(earlierFormat.utf8).write(to: url)

        XCTAssertEqual(DevinCloudSpendStore(url: url).buckets, expectedBuckets)
    }

    func testLedgerIsMovedFromWhereEarlierVersionsKeptIt() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let oldURL = temporaryLedgerURL()
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: DevinCloudSpendStore(url: oldURL))

        let moved = DevinCloudSpendStore(url: temporaryLedgerURL(), movedFrom: oldURL)

        XCTAssertEqual(moved.buckets, expectedBuckets)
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

    func testRecordingRemembersWhenSessionsWereLastListed() {
        let expectedLastListedAt = Self.date("2026-06-24")
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())

        record([], in: store)

        XCTAssertEqual(store.lastListedAt, expectedLastListedAt)
    }

    func testListTimeWithinTheSameHourIsNotMovedOn() {
        let expectedLastListedAt = Self.date("2026-06-24")
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())
        record([], in: store)

        record([], in: store, secondsLater: 600)

        XCTAssertEqual(store.lastListedAt, expectedLastListedAt)
    }

    func testListTimeMovesOnAfterAnHour() {
        let expectedLastListedAt = Self.date("2026-06-24").addingTimeInterval(3600)
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())
        record([], in: store)

        record([], in: store, secondsLater: 3600)

        XCTAssertEqual(store.lastListedAt, expectedLastListedAt)
    }

    func testStoreHasNeverListedBeforeItsFirstRecord() {
        XCTAssertNil(DevinCloudSpendStore(url: temporaryLedgerURL()).lastListedAt)
    }

    func testSkippingACatchUpCountsAsHavingListed() {
        let expectedLastListedAt = Self.date("2026-06-24")
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())

        store.skipCatchUp(at: Self.date("2026-06-24"))

        XCTAssertEqual(store.lastListedAt, expectedLastListedAt)
    }

    func testSessionSpendingOnThreeDaysCountsOnceInTheWindow() {
        let expectedSessionCount = 1
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-22")
        record([session("a", dollars: 8, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-23")
        record([session("a", dollars: 9, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-24")

        XCTAssertEqual(ledger.sessionCount(from: "2026-05-26", through: "2026-06-24"), expectedSessionCount)
    }

    func testSessionThatLastSpentBeforeTheGivenDayIsNotCounted() {
        let expectedSessionCount = 0
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 5, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-22")

        XCTAssertEqual(ledger.sessionCount(from: "2026-06-23", through: "2026-06-24"), expectedSessionCount)
    }

    func testSessionThatNeverSpentIsNotCounted() {
        let expectedSessionCount = 0
        var ledger = DevinCloudSpendLedger()
        record([session("a", dollars: 0, mode: "fusion", createdOn: "2026-06-22")], in: &ledger, on: "2026-06-22")

        XCTAssertEqual(ledger.sessionCount(from: "2026-05-26", through: "2026-06-24"), expectedSessionCount)
    }

    func testAnotherAccountsTokenStartsAnEmptyLedger() {
        let expectedBuckets: DayModelBuckets = [:]
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())
        store.setOwner("org_1/user-1")
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: store)

        store.setOwner("org_1/user-2")

        XCTAssertEqual(store.buckets, expectedBuckets)
    }

    func testAnotherAccountsTokenIsCaughtUpFromTheStart() {
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())
        store.setOwner("org_1/user-1")
        record([], in: store)

        store.setOwner("org_1/user-2")

        XCTAssertNil(store.lastListedAt)
    }

    func testSameAccountsTokenKeepsItsSpend() {
        let expectedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let store = DevinCloudSpendStore(url: temporaryLedgerURL())
        store.setOwner("org_1/user-1")
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: store)

        store.setOwner("org_1/user-1")

        XCTAssertEqual(store.buckets, expectedBuckets)
    }

    func testConfirmingTheSameOwnerDoesNotWriteSpendStillWaitingForItsMinute() {
        let expectedSavedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        let url = temporaryLedgerURL()
        let store = DevinCloudSpendStore(url: url)
        store.setOwner("org_1/user-1")
        record([session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")], in: store)
        record([session("a", dollars: 15, mode: "fusion", createdOn: "2026-06-24")], in: store, secondsLater: 10)

        store.setOwner("org_1/user-1")

        XCTAssertEqual(DevinCloudSpendStore(url: url).buckets, expectedSavedBuckets)
    }

    func testSpendWhoseSaveFailedIsWrittenByTheNextChange() throws {
        let expectedSavedBuckets: DayModelBuckets = [
            "2026-06-24": ["fusion": ModelTokenTotals(costNanos: Self.twelveFiftyNanos, requestCount: 1, pricedCount: 1)],
        ]
        // A file where the ledger's folder should be makes every write fail.
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("DevinCloudSpendBlocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        addTeardownBlock { try? FileManager.default.removeItem(at: blocker) }
        let url = blocker.appendingPathComponent("ledger.json")
        let store = DevinCloudSpendStore(url: url)
        let listed = [session("a", dollars: 12.5, mode: "fusion", createdOn: "2026-06-24")]
        record(listed, in: store)
        try FileManager.default.removeItem(at: blocker)

        record(listed, in: store, secondsLater: 10)

        XCTAssertEqual(DevinCloudSpendStore(url: url).buckets, expectedSavedBuckets)
    }

    @MainActor
    func testDashboardShowsTheWindowsDistinctSessionCount() {
        let expectedValues = ["$2.50", "1", "$15.00", "1", "Fusion"]
        var report = cloudReport()
        report.windowSessionCount = 1

        XCTAssertEqual(CostDashboardView.statItems(report, selected: nil).map(\.value), expectedValues)
    }

    @MainActor
    func testBreakdownRowShowsTheWindowsDistinctSessionCount() {
        let expectedDetail = "$15.00 \u{B7} 1 session \u{B7} Fusion"
        var report = cloudReport()
        report.windowSessionCount = 1

        XCTAssertEqual(UsageDetailView.breakdownDetail(report), expectedDetail)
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
            historyURL: emptyRoot.appendingPathComponent("history.json"),
            additionalSpend: AdditionalSpend(buckets: { cloudBuckets }, sessionCount: { _, _ in 1 })
        )

        await store.refresh()

        XCTAssertEqual(store.buckets, cloudBuckets)
    }

    @MainActor
    func testCostStoresReportCarriesTheDistinctSessionCountSinceItsWindowStart() async {
        let expectedSessionCount = 7
        let emptyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("DevinCloudSpendScan-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: emptyRoot) }
        let windowStartDay = DailyCostReport.dayKey(
            Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: Date())) ?? Date(),
            calendar: .current
        )
        let store = CostHistoryStore(
            windowDays: 30,
            calendar: .current,
            provider: .devin,
            pricing: PricingCatalog(config: .devin, fallbackBundle: .main, snapshotURL: nil, fetchCatalog: { nil }),
            projectsRoots: [emptyRoot],
            cacheURL: emptyRoot.appendingPathComponent("cache.json"),
            historyURL: emptyRoot.appendingPathComponent("history.json"),
            additionalSpend: AdditionalSpend(buckets: { [:] }, sessionCount: { firstDay, _ in firstDay == windowStartDay ? 7 : -1 })
        )

        await store.refresh()

        XCTAssertEqual(store.report(over: .month)?.windowSessionCount, expectedSessionCount)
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
        isCatchUp: Bool = false,
        secondsLater: TimeInterval = 0
    ) {
        store.record(
            listed,
            isCatchUp: isCatchUp,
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
