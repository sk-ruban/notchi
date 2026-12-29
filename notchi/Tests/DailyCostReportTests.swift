import SwiftUI
import XCTest
import os
@testable import notchi

final class CostHistoryStoreTests: XCTestCase {
    @MainActor
    func testStoreWhosePricingCannotRefreshScansOnceAtLaunch() async {
        let scanCount = OSAllocatedUnfairLock(initialState: 0)
        let catalog = PricingCatalog(config: .devin, fallbackBundle: .main, snapshotURL: nil, fetchCatalog: { nil })
        let store = CostHistoryStore(windowDays: 30, calendar: .current, provider: .devin,
                                     pricingCatalog: catalog) { _ in
            scanCount.withLock { $0 += 1 }
            return [:]
        }

        await store.refresh()

        XCTAssertEqual(scanCount.withLock { $0 }, 1)
    }

    @MainActor
    func testStoresSharingAPriceListDownloadItOnce() async {
        let fetchCount = OSAllocatedUnfairLock(initialState: 0)
        let catalog = PricingCatalog(config: .claude, fallbackBundle: .main, snapshotURL: nil, fetchCatalog: {
            fetchCount.withLock { $0 += 1 }
            return nil
        })
        let clock = PricingRefreshClock()
        let work = CostHistoryStore(windowDays: 30, calendar: .current, provider: .claude,
                                    pricingCatalog: catalog, pricingClock: clock) { _ in [:] }
        let personal = CostHistoryStore(windowDays: 30, calendar: .current, provider: .claude,
                                        pricingCatalog: catalog, pricingClock: clock) { _ in [:] }

        await work.refresh()
        await personal.refresh()

        XCTAssertEqual(fetchCount.withLock { $0 }, 1)
    }

    @MainActor
    func testStorePublishesReportFromInjectedScan() async {
        var buckets: DayModelBuckets = [:]
        buckets[DailyCostReport.dayKey(Date(), calendar: .current)] =
            ["claude-opus-4": ModelTokenTotals(input: 10, output: 5, costNanos: 3_000_000_000,
                                               requestCount: 1, pricedCount: 1)]
        let store = CostHistoryStore(windowDays: 30, calendar: .current,
            scanProvider: { _ in buckets })
        await store.refresh()
        XCTAssertEqual(store.report?.todayCostUSD ?? 0, 3.0, accuracy: 1e-9)
        XCTAssertEqual(store.report?.topModel, "claude-opus-4")
        XCTAssertFalse(store.isScanning)
    }

    @MainActor
    func testRefreshStampsConfiguredProviderOnReport() async {
        let buckets: DayModelBuckets = [
            "2026-06-25": ["gpt-5.5": ModelTokenTotals(input: 100, output: 50, costNanos: 1_000,
                                                       requestCount: 1, pricedCount: 1)]
        ]
        let store = CostHistoryStore(windowDays: 7, calendar: .current, provider: .codex,
            scanProvider: { _ in buckets })
        await store.refresh()
        XCTAssertEqual(store.report?.provider, .codex)
    }

    @MainActor
    func testRefreshDefaultsToClaudeProvider() async {
        let store = CostHistoryStore(windowDays: 7, calendar: .current, scanProvider: { _ in [:] })
        await store.refresh()
        XCTAssertEqual(store.report?.provider, .claude)
    }

    /// Writes one assistant usage line timestamped now under `root/projects`.
    private func writeSession(root: URL, model: String, inputTokens: Int, outputTokens: Int,
                              requestId: String = "r1") throws {
        let projectDir = root.appendingPathComponent("projects/p", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        let line = """
        {"type":"assistant","timestamp":"\(ISO8601DateFormatter().string(from: Date()))","requestId":"\(requestId)",\
        "message":{"id":"m-\(requestId)","model":"\(model)",\
        "usage":{"input_tokens":\(inputTokens),"output_tokens":\(outputTokens),\
        "cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}

        """
        try line.data(using: .utf8)!.write(to: projectDir.appendingPathComponent("\(requestId).jsonl"))
    }

    @MainActor
    private func storeScanningSession(model: String, inputTokens: Int, outputTokens: Int,
                                      catalog: PricingCatalog,
                                      root: URL = FileManager.default.temporaryDirectory
                                          .appendingPathComponent(UUID().uuidString)) throws -> CostHistoryStore {
        try writeSession(root: root, model: model, inputTokens: inputTokens, outputTokens: outputTokens)
        return CostHistoryStore(windowDays: 30, calendar: .current, pricing: catalog,
                                projectsRoots: [root.appendingPathComponent("projects")],
                                cacheURL: root.appendingPathComponent("cache.json"))
    }

    @MainActor
    func testRefreshWithUnchangedLogsLeavesCacheFileUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cacheURL = root.appendingPathComponent("cache.json")
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: { nil })
        let store = try storeScanningSession(model: "claude-sonnet-4-6", inputTokens: 10, outputTokens: 5,
                                             catalog: catalog, root: root)
        await store.refresh()
        let marker = Data("cache already in memory".utf8)
        try marker.write(to: cacheURL)

        await store.refresh()

        XCTAssertEqual(try Data(contentsOf: cacheURL), marker)
    }

    @MainActor
    func testRefreshWithNewUsageSavesItToTheCacheFile() async throws {
        let firstInput = 10
        let laterInput = 100
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: { nil })
        let store = try storeScanningSession(model: "claude-sonnet-4-6", inputTokens: firstInput, outputTokens: 0,
                                             catalog: catalog, root: root)
        await store.refresh()
        try writeSession(root: root, model: "claude-sonnet-4-6", inputTokens: laterInput, outputTokens: 0,
                         requestId: "r2")

        await store.refresh()

        let saved = CostUsageCacheStore.load(url: root.appendingPathComponent("cache.json"))
        let savedInput = saved.buckets.values.flatMap(\.values).map(\.input).reduce(0, +)
        XCTAssertEqual(savedInput, firstInput + laterInput)
    }

    @MainActor
    func testCacheThatFailedToSaveIsSavedOnTheNextRefresh() async throws {
        let inputTokens = 10
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try writeSession(root: root, model: "claude-sonnet-4-6", inputTokens: inputTokens, outputTokens: 0)
        let blocker = root.appendingPathComponent("caches")
        try Data().write(to: blocker)
        let cacheURL = blocker.appendingPathComponent("cache.json")
        let store = CostHistoryStore(windowDays: 30, calendar: .current,
                                     pricing: PricingCatalog(fallbackBundle: .main, fetchCatalog: { nil }),
                                     projectsRoots: [root.appendingPathComponent("projects")], cacheURL: cacheURL)
        await store.refresh()
        try FileManager.default.removeItem(at: blocker)

        await store.refresh()

        let saved = CostUsageCacheStore.load(url: cacheURL)
        XCTAssertEqual(saved.buckets.values.flatMap(\.values).map(\.input).reduce(0, +), inputTokens)
    }

    private actor FetchCounter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    @MainActor
    func testRefreshPricesModelReleasedAfterLaunchWithoutRestart() async throws {
        let newModel = "claude-released-after-launch-1"
        let inputPerMillion = 2.0
        let outputPerMillion = 10.0
        let inputTokens = 1_000
        let outputTokens = 500
        let expectedCostUSD = Double(inputTokens) * inputPerMillion / 1_000_000
            + Double(outputTokens) * outputPerMillion / 1_000_000

        // The anchors are included so the refresh passes the plausibility guard.
        let modelsDev = """
        {"anthropic":{"models":{
          "\(newModel)":{"cost":{"input":\(inputPerMillion),"output":\(outputPerMillion)}},
          "claude-sonnet-4-6":{"cost":{"input":3,"output":15}},
          "claude-opus-4-8":{"cost":{"input":5,"output":25}}
        }}}
        """.data(using: .utf8)!
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: { modelsDev })
        XCTAssertNil(catalog.pricing(model: newModel), "precondition: launch-time pricing lacks the new model")

        let store = try storeScanningSession(model: newModel, inputTokens: inputTokens,
                                             outputTokens: outputTokens, catalog: catalog)
        await store.refresh()

        XCTAssertEqual(store.report?.todayCostUSD ?? 0, expectedCostUSD, accuracy: 1e-12)
        XCTAssertEqual(store.report?.entries.last?.pricedFraction, 1)
    }

    @MainActor
    func testUnpriceableModelFetchesCatalogOnceWithinRetryInterval() async throws {
        let counter = FetchCounter()
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: {
            await counter.increment()
            return nil
        })
        let store = try storeScanningSession(model: "model-models-dev-never-lists",
                                             inputTokens: 10, outputTokens: 5, catalog: catalog)
        await store.refresh()
        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 1)
    }

    private static let unpricedRequest = ModelTokenTotals(input: 10, output: 5, requestCount: 1, pricedCount: 0)
    private static let pastHourlyRetry: TimeInterval = 2 * 60 * 60
    private static let pastDailyRetry: TimeInterval = 25 * 60 * 60
    // The anchors pass the plausibility guard, so a fetch returning this succeeds without pricing the test's models.
    private static let plausibleModelsDev = Data("""
        {"anthropic":{"models":{
          "claude-sonnet-4-6":{"cost":{"input":3,"output":15}},
          "claude-opus-4-8":{"cost":{"input":5,"output":25}}
        }}}
        """.utf8)

    private func countingCatalog(_ counter: FetchCounter, succeeds: Bool = true) -> PricingCatalog {
        PricingCatalog(fallbackBundle: .main, fetchCatalog: {
            await counter.increment()
            return succeeds ? Self.plausibleModelsDev : nil
        })
    }

    /// A store whose scans report every model in `unpricedModels` as unpriced today.
    @MainActor
    private func storeReportingUnpriced(_ unpricedModels: OSAllocatedUnfairLock<[String]>,
                                        catalog: PricingCatalog, clock: PricingRefreshClock) -> CostHistoryStore {
        let dayKey = DailyCostReport.dayKey(Date(), calendar: .current)
        return CostHistoryStore(windowDays: 30, calendar: .current, provider: .claude,
                                pricingCatalog: catalog, pricingClock: clock) { _ in
            let models = unpricedModels.withLock { $0 }
            return [dayKey: Dictionary(uniqueKeysWithValues: models.map { ($0, Self.unpricedRequest) })]
        }
    }

    @MainActor
    func testUnpricedModelIsRefetchedAnHourAfterAFetchThatDidNotListIt() async {
        let counter = FetchCounter()
        let clock = PricingRefreshClock()
        let store = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["claude-released-today"]),
                                           catalog: countingCatalog(counter), clock: clock)
        await store.refresh()
        clock.lastRefresh = Date().addingTimeInterval(-Self.pastHourlyRetry)

        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 2)
    }

    @MainActor
    func testModelStillUnlistedAfterADayIsNotRefetchedAfterAnHour() async {
        let counter = FetchCounter()
        let clock = PricingRefreshClock()
        let store = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["proxy-model"]),
                                           catalog: countingCatalog(counter), clock: clock)
        await store.refresh()
        clock.unlistedSince["proxy-model"] = Date().addingTimeInterval(-Self.pastDailyRetry)
        clock.lastRefresh = Date().addingTimeInterval(-Self.pastHourlyRetry)

        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 1)
    }

    @MainActor
    func testRefetchKeepsWhenAModelWasFirstUnlisted() async {
        let clock = PricingRefreshClock()
        let store = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["proxy-model"]),
                                           catalog: countingCatalog(FetchCounter()), clock: clock)
        let firstUnlisted = Date().addingTimeInterval(-Self.pastHourlyRetry)
        clock.unlistedSince["proxy-model"] = firstUnlisted

        await store.refresh()

        XCTAssertEqual(clock.unlistedSince, ["proxy-model": firstUnlisted])
    }

    @MainActor
    func testRelaunchKeepsWhenAModelWasFirstUnlisted() async throws {
        let key = "unlistedSince"
        let suiteName = "CostHistoryStoreTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let firstUnlisted = Date(timeIntervalSinceReferenceDate: 800_000_000)
        PricingRefreshClock(unlistedSinceKey: key, defaults: defaults).unlistedSince = ["proxy-model": firstUnlisted]

        let relaunched = PricingRefreshClock(unlistedSinceKey: key, defaults: defaults)

        XCTAssertEqual(relaunched.unlistedSince, ["proxy-model": firstUnlisted])
    }

    @MainActor
    func testModelStillUnlistedAfterADayIsRefetchedDaily() async {
        let counter = FetchCounter()
        let clock = PricingRefreshClock()
        let store = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["proxy-model"]),
                                           catalog: countingCatalog(counter), clock: clock)
        await store.refresh()
        clock.unlistedSince["proxy-model"] = Date().addingTimeInterval(-Self.pastDailyRetry)
        clock.lastRefresh = Date().addingTimeInterval(-Self.pastDailyRetry)

        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 2)
    }

    @MainActor
    func testNewlyUnpricedModelIsFetchedOnceAnHourHasPassed() async {
        let counter = FetchCounter()
        let clock = PricingRefreshClock()
        let unpricedModels = OSAllocatedUnfairLock(initialState: ["proxy-model"])
        let store = storeReportingUnpriced(unpricedModels, catalog: countingCatalog(counter), clock: clock)
        await store.refresh()
        clock.unlistedSince["proxy-model"] = Date().addingTimeInterval(-Self.pastDailyRetry)
        unpricedModels.withLock { $0.append("claude-released-today") }
        clock.lastRefresh = Date().addingTimeInterval(-Self.pastHourlyRetry)

        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 2)
    }

    @MainActor
    func testNewlyUnpricedModelWaitsAnHourAfterTheLastFetch() async {
        let counter = FetchCounter()
        let unpricedModels = OSAllocatedUnfairLock(initialState: ["proxy-model"])
        let store = storeReportingUnpriced(unpricedModels, catalog: countingCatalog(counter),
                                           clock: PricingRefreshClock())
        await store.refresh()
        unpricedModels.withLock { $0.append("claude-released-today") }

        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 1)
    }

    @MainActor
    func testUnpricedModelIsRetriedAfterAnHourWhenTheFetchFailed() async {
        let counter = FetchCounter()
        let clock = PricingRefreshClock()
        let store = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["proxy-model"]),
                                           catalog: countingCatalog(counter, succeeds: false), clock: clock)
        await store.refresh()
        clock.lastRefresh = Date().addingTimeInterval(-Self.pastHourlyRetry)

        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 2)
    }

    @MainActor
    func testModelUnlistedForOverADayIsRetriedAfterAnHourWhenTheFetchFailed() async {
        let counter = FetchCounter()
        let clock = PricingRefreshClock()
        clock.unlistedSince["proxy-model"] = Date().addingTimeInterval(-Self.pastDailyRetry)
        let store = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["proxy-model"]),
                                           catalog: countingCatalog(counter, succeeds: false), clock: clock)
        await store.refresh()
        clock.lastRefresh = Date().addingTimeInterval(-Self.pastHourlyRetry)

        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 2)
    }

    @MainActor
    func testStoresSharingAPriceListFetchOnceAnHourBetweenThem() async {
        let counter = FetchCounter()
        let catalog = countingCatalog(counter)
        let clock = PricingRefreshClock()
        let work = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["proxy-model"]),
                                          catalog: catalog, clock: clock)
        let personal = storeReportingUnpriced(OSAllocatedUnfairLock(initialState: ["other-proxy-model"]),
                                              catalog: catalog, clock: clock)
        await work.refresh()
        await personal.refresh()
        clock.lastRefresh = Date().addingTimeInterval(-Self.pastHourlyRetry)
        await personal.refresh()

        await work.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 2)
    }

    @MainActor
    func testFirstRefreshFetchesCatalogWhenEveryModelIsPriced() async throws {
        let counter = FetchCounter()
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: {
            await counter.increment()
            return nil
        })
        let store = try storeScanningSession(model: "claude-sonnet-4-6",
                                             inputTokens: 10, outputTokens: 5, catalog: catalog)
        XCTAssertNotNil(catalog.pricing(model: "claude-sonnet-4-6"), "precondition: fallback prices the model")
        await store.refresh()

        let fetches = await counter.count
        XCTAssertEqual(fetches, 1, "launch refresh must still pick up price changes for known models")
    }

    @MainActor
    func testScanIsPublishedBeforeSlowCatalogFetchCompletes() async throws {
        let inputTokens = 10
        let outputTokens = 5
        let (fetchStarted, fetchStartedContinuation) = AsyncStream<Void>.makeStream()
        let (fetchRelease, fetchReleaseContinuation) = AsyncStream<Void>.makeStream()
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: {
            fetchStartedContinuation.yield()
            for await _ in fetchRelease {}
            return nil
        })
        let store = try storeScanningSession(model: "model-models-dev-never-lists",
                                             inputTokens: inputTokens, outputTokens: outputTokens,
                                             catalog: catalog)

        let refresh = Task { await store.refresh() }
        for await _ in fetchStarted { break }

        XCTAssertEqual(store.report?.todayTokens, inputTokens + outputTokens)
        fetchReleaseContinuation.finish()
        await refresh.value
    }

    @MainActor
    func testTimerRefreshesDuringAScanDoNotMakeItRepeat() async throws {
        let launchScanPlusPostFetchRescan = 2
        let scanCount = OSAllocatedUnfairLock(initialState: 0)
        let counter = FetchCounter()
        let (launchScanStarted, launchScanStartedContinuation) = AsyncStream<Void>.makeStream()
        let (launchScanRelease, launchScanReleaseContinuation) = AsyncStream<Void>.makeStream()
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: {
            await counter.increment()
            return nil
        })
        let store = CostHistoryStore(windowDays: 30, calendar: .current, provider: .claude,
                                     pricingCatalog: catalog) { _ in
            let scan = scanCount.withLock { $0 += 1; return $0 }
            if scan == 1 {
                launchScanStartedContinuation.yield()
                for await _ in launchScanRelease {}
            }
            return [:]
        }

        let launchRefresh = Task { await store.refresh() }
        for await _ in launchScanStarted { break }
        await store.refresh()
        await store.refresh()
        launchScanReleaseContinuation.finish()
        await launchRefresh.value

        XCTAssertEqual(scanCount.withLock { $0 }, launchScanPlusPostFetchRescan)
        let fetches = await counter.count
        XCTAssertEqual(fetches, 1)
    }

    @MainActor
    func testFetchFinishingDuringTimerScanStillRepricesReport() async throws {
        let pricedCostNanos = 7_000_000
        let unpriced = ModelTokenTotals(input: 10, output: 5, requestCount: 1, pricedCount: 0)
        let priced = ModelTokenTotals(input: 10, output: 5, costNanos: pricedCostNanos,
                                      requestCount: 1, pricedCount: 1)
        let dayKey = DailyCostReport.dayKey(Date(), calendar: .current)
        let catalogFetched = OSAllocatedUnfairLock(initialState: false)
        let scanCount = OSAllocatedUnfairLock(initialState: 0)
        let (fetchStarted, fetchStartedContinuation) = AsyncStream<Void>.makeStream()
        let (fetchRelease, fetchReleaseContinuation) = AsyncStream<Void>.makeStream()
        let (timerScanStarted, timerScanStartedContinuation) = AsyncStream<Void>.makeStream()
        let (timerScanRelease, timerScanReleaseContinuation) = AsyncStream<Void>.makeStream()
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: {
            fetchStartedContinuation.yield()
            for await _ in fetchRelease {}
            catalogFetched.withLock { $0 = true }
            return nil
        })
        let store = CostHistoryStore(windowDays: 30, calendar: .current, provider: .claude,
                                     pricingCatalog: catalog) { _ in
            // A scan prices the model only if it started after the catalog fetch landed.
            let sawFetchedCatalog = catalogFetched.withLock { $0 }
            let scan = scanCount.withLock { $0 += 1; return $0 }
            if scan == 2 {
                timerScanStartedContinuation.yield()
                for await _ in timerScanRelease {}
            }
            return [dayKey: ["claude-new": sawFetchedCatalog ? priced : unpriced]]
        }

        let launchRefresh = Task { await store.refresh() }
        for await _ in fetchStarted { break }
        let timerRefresh = Task { await store.refresh() }
        for await _ in timerScanStarted { break }
        fetchReleaseContinuation.finish()
        await launchRefresh.value
        timerScanReleaseContinuation.finish()
        await timerRefresh.value

        XCTAssertEqual(store.report?.todayCostUSD ?? 0, Double(pricedCostNanos) / 1_000_000_000, accuracy: 1e-12)
    }

    @MainActor
    func testRefreshScansNewUsageWhileCatalogFetchIsPending() async throws {
        let firstTokens = (input: 10, output: 5)
        let laterTokens = (input: 100, output: 50)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let (fetchStarted, fetchStartedContinuation) = AsyncStream<Void>.makeStream()
        let (fetchRelease, fetchReleaseContinuation) = AsyncStream<Void>.makeStream()
        let catalog = PricingCatalog(fallbackBundle: .main, fetchCatalog: {
            fetchStartedContinuation.yield()
            for await _ in fetchRelease {}
            return nil
        })
        let store = try storeScanningSession(model: "model-models-dev-never-lists",
                                             inputTokens: firstTokens.input, outputTokens: firstTokens.output,
                                             catalog: catalog, root: root)

        let pendingFetch = Task { await store.refresh() }
        for await _ in fetchStarted { break }
        try writeSession(root: root, model: "model-models-dev-never-lists",
                         inputTokens: laterTokens.input, outputTokens: laterTokens.output, requestId: "r2")
        await store.refresh()

        XCTAssertEqual(store.report?.todayTokens,
                       firstTokens.input + firstTokens.output + laterTokens.input + laterTokens.output)
        fetchReleaseContinuation.finish()
        await pendingFetch.value
    }
}

final class DailyCostReportTests: XCTestCase {
    private func day(_ s: String) -> Date {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)!
    }

    func testReportDerivesHeadlineStatsAndGapFills() {
        var buckets: DayModelBuckets = [:]
        buckets["2026-06-22"] = ["claude-sonnet-4": ModelTokenTotals(
            input: 100, output: 50, costNanos: 2_000_000_000, requestCount: 1, pricedCount: 1)]
        buckets["2026-06-24"] = [
            "claude-opus-4": ModelTokenTotals(
                input: 300, output: 100, costNanos: 9_000_000_000, requestCount: 2, pricedCount: 2),
            "claude-sonnet-4": ModelTokenTotals(
                input: 200, output: 20, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1)]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.make(
            provider: .claude, buckets: buckets,
            windowStart: day("2026-06-20"), today: day("2026-06-24"), calendar: cal)

        // window 06-20..06-24 → gap-filled ascending indices: 0=20, 1=21, 2=22, 3=23, 4=24
        XCTAssertEqual(report.entries.count, 5)
        XCTAssertEqual(report.entries[1].costUSD, 0, accuracy: 1e-9)   // 21st: no activity
        XCTAssertEqual(report.entries[2].costUSD, 2.0, accuracy: 1e-9) // 22nd: $2
        XCTAssertEqual(report.windowCostUSD, 12.0, accuracy: 1e-9)     // 2 + 9 + 1
        XCTAssertEqual(report.windowTokens, 100 + 50 + 300 + 100 + 200 + 20)
        XCTAssertEqual(report.todayCostUSD, 10.0, accuracy: 1e-9)      // 24th: 9 + 1
        XCTAssertEqual(report.todayTokens, 300 + 100 + 200 + 20)      // 24th: all models summed
        XCTAssertEqual(report.topModel, "claude-opus-4")              // highest cost across window
    }

    func testTopModelTieOnCostIsBrokenByTokensThenName() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!

        var unpriced: DayModelBuckets = [:]
        unpriced["2026-06-24"] = [
            "gpt-5.6-sol": ModelTokenTotals(input: 900, output: 100, costNanos: 0,
                                            requestCount: 3, pricedCount: 0),
            "gpt-5.6-luna": ModelTokenTotals(input: 100, output: 50, costNanos: 0,
                                             requestCount: 1, pricedCount: 0)]
        let unpricedReport = DailyCostReport.make(
            provider: .codex, buckets: unpriced,
            windowStart: day("2026-06-20"), today: day("2026-06-24"), calendar: cal)
        XCTAssertEqual(unpricedReport.topModel, "gpt-5.6-sol", "more tokens must win a cost tie")

        var identical: DayModelBuckets = [:]
        identical["2026-06-24"] = [
            "gpt-5.5": ModelTokenTotals(input: 100, output: 50, costNanos: 5_000,
                                        requestCount: 1, pricedCount: 1),
            "gpt-5.4": ModelTokenTotals(input: 100, output: 50, costNanos: 5_000,
                                        requestCount: 1, pricedCount: 1)]
        let identicalReport = DailyCostReport.make(
            provider: .codex, buckets: identical,
            windowStart: day("2026-06-20"), today: day("2026-06-24"), calendar: cal)
        XCTAssertEqual(identicalReport.topModel, "gpt-5.4", "lowest name must win an exact tie")
    }

    func testEntriesCarryTheirOwnTopModel() {
        var buckets: DayModelBuckets = [:]
        buckets["2026-06-22"] = [
            "claude-sonnet-4": ModelTokenTotals(
                input: 100, output: 50, costNanos: 8_000_000_000, requestCount: 1, pricedCount: 1),
            "claude-opus-4": ModelTokenTotals(
                input: 10, output: 5, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1)]
        buckets["2026-06-24"] = [
            "claude-opus-4": ModelTokenTotals(
                input: 300, output: 100, costNanos: 9_000_000_000, requestCount: 2, pricedCount: 2)]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.make(
            provider: .claude, buckets: buckets,
            windowStart: day("2026-06-20"), today: day("2026-06-24"), calendar: cal)

        XCTAssertEqual(report.entries[2].topModel, "claude-sonnet-4")
        XCTAssertEqual(report.entries[4].topModel, "claude-opus-4")
        XCTAssertNil(report.entries[1].topModel)
        XCTAssertEqual(report.topModel, "claude-opus-4")
    }

    @MainActor
    func testSizingFitsModelColumnToTheReferenceOnly() {
        var buckets: DayModelBuckets = [:]
        buckets["2026-06-22"] = ["daybreak-blue-preview": ModelTokenTotals(
            input: 100, output: 50, costNanos: 8_000_000_000, requestCount: 1, pricedCount: 1)]
        buckets["2026-06-24"] = ["gpt-5.5": ModelTokenTotals(
            input: 300, output: 100, costNanos: 9_000_000_000, requestCount: 2, pricedCount: 2)]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.make(
            provider: .codex, buckets: buckets,
            windowStart: day("2026-06-20"), today: day("2026-06-24"), calendar: cal)

        let sets = CostDashboardView.sizingValueSets(report)
        let modelColumn = sets.map { $0[$0.count - 1] }

        XCTAssertEqual(sets.count, 3, "unselected + one per active day")
        XCTAssertEqual(modelColumn, ["Opus 4.8", "Opus 4.8", "Opus 4.8"])
    }

    func testSegmentsShadeWindowTopTwoModelsAndFoldRestIntoOther() {
        var buckets: DayModelBuckets = [:]
        buckets["2026-06-22"] = [
            "claude-opus-4": ModelTokenTotals(
                input: 10, output: 5, costNanos: 9_000_000_000, requestCount: 1, pricedCount: 1),
            "claude-sonnet-4": ModelTokenTotals(
                input: 10, output: 5, costNanos: 4_000_000_000, requestCount: 1, pricedCount: 1),
            "claude-haiku-4": ModelTokenTotals(
                input: 10, output: 5, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1),
            "claude-fable-5": ModelTokenTotals(
                input: 10, output: 5, costNanos: 2_000_000_000, requestCount: 1, pricedCount: 1)]
        buckets["2026-06-24"] = [
            "claude-sonnet-4": ModelTokenTotals(
                input: 10, output: 5, costNanos: 3_000_000_000, requestCount: 1, pricedCount: 1)]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.make(
            provider: .claude, buckets: buckets,
            windowStart: day("2026-06-22"), today: day("2026-06-24"), calendar: cal)

        let first = report.entries[0].segments
        XCTAssertEqual(first.map(\.rank), [0, 1, 2])
        XCTAssertEqual(first[0].costUSD, 9.0, accuracy: 1e-9)
        XCTAssertEqual(first[1].costUSD, 4.0, accuracy: 1e-9)
        XCTAssertEqual(first[2].costUSD, 3.0, accuracy: 1e-9)
        XCTAssertEqual(first[0].models, ["claude-opus-4"])
        XCTAssertEqual(first[2].models, ["claude-fable-5", "claude-haiku-4"])

        XCTAssertEqual(
            report.entries[2].segments,
            [DailyCostReport.Segment(rank: 1, modelCosts: [.init(model: "claude-sonnet-4", costUSD: 3.0)])])

        XCTAssertEqual(report.entries[1].segments, [])
    }

    /// The window's top two models are only used on its first day.
    private func lastDayTooltipLabels(costs: [String: Int], series: [CostSeries] = []) throws -> [String] {
        func models(_ dollars: [String: Int]) -> [String: ModelTokenTotals] {
            dollars.mapValues { ModelTokenTotals(output: 1, costNanos: $0 * 1_000_000_000, requestCount: 1, pricedCount: 1) }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.make(
            provider: .claude,
            buckets: [
                "2026-06-22": models(["claude-fable-5": 900, "claude-opus-4-5": 800]),
                "2026-06-24": models(costs),
            ],
            windowStart: day("2026-06-22"), today: day("2026-06-24"), calendar: cal)
        return try CostDashboardView.tooltipRows(XCTUnwrap(report.entries.last), series: series).map(\.label)
    }

    func testTooltipNamesEveryModelOutsideTheWindowsTopTwo() throws {
        XCTAssertEqual(
            try lastDayTooltipLabels(costs: ["claude-sonnet-5-6": 2, "claude-opus-5-6": 16]),
            ["Opus 5.6 $16.00", "Sonnet 5.6 $2.00"])
    }

    func testTooltipNamesSixModelsWithoutAnOtherRow() throws {
        XCTAssertEqual(
            try lastDayTooltipLabels(costs: [
                "claude-fable-5": 9, "claude-opus-4-5": 8,
                "claude-a": 6, "claude-b": 5, "claude-c": 4, "claude-d": 3,
            ]),
            ["Fable 5 $9.00", "Opus 4.5 $8.00", "A $6.00", "B $5.00", "C $4.00", "D $3.00"])
    }

    func testTooltipFoldsTheCheapestModelsPastSixRowsIntoOther() throws {
        XCTAssertEqual(
            try lastDayTooltipLabels(costs: [
                "claude-fable-5": 9, "claude-opus-4-5": 8,
                "claude-a": 6, "claude-b": 5, "claude-c": 4, "claude-d": 3, "claude-e": 2,
            ]),
            ["Fable 5 $9.00", "Opus 4.5 $8.00", "A $6.00", "B $5.00", "C $4.00", "Other $5.00"])
    }

    func testTooltipOfADayWithNoSpendHasNoRows() throws {
        XCTAssertEqual(try lastDayTooltipLabels(costs: [:]), [])
    }

    func testTooltipNamesASeriesInsteadOfItsKey() throws {
        let account = CostSeries(key: "claude-fable-5", name: "Work", color: .orange)

        XCTAssertEqual(try lastDayTooltipLabels(costs: ["claude-fable-5": 9], series: [account]), ["Work $9.00"])
    }

    func testCombinedReportStacksProvidersAndRanksRealModels() {
        var claude: DayModelBuckets = [:]
        claude["2026-06-23"] = [
            "claude-fable-5": ModelTokenTotals(
                input: 100, output: 50, costNanos: 2_000_000_000, requestCount: 1, pricedCount: 1),
            "claude-haiku-4": ModelTokenTotals(
                input: 10, output: 5, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1)]
        var codex: DayModelBuckets = [:]
        codex["2026-06-23"] = ["gpt-5.5": ModelTokenTotals(
            input: 200, output: 80, costNanos: 8_000_000_000, requestCount: 2, pricedCount: 2)]
        codex["2026-06-24"] = ["gpt-5.5": ModelTokenTotals(
            input: 50, output: 20, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1)]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.combinedAcrossProviders(
            [(.claude, claude), (.codex, codex)],
            windowStart: day("2026-06-22"), today: day("2026-06-24"), calendar: cal)

        let mixedDay = report.entries[1]
        XCTAssertEqual(mixedDay.costUSD, 11.0, accuracy: 1e-9)
        XCTAssertEqual(mixedDay.segments.map(\.models), [["claude"], ["codex"]])
        XCTAssertEqual(mixedDay.segments[0].costUSD, 3.0, accuracy: 1e-9)
        XCTAssertEqual(mixedDay.segments[1].costUSD, 8.0, accuracy: 1e-9)

        XCTAssertEqual(mixedDay.topModel, "gpt-5.5")
        XCTAssertEqual(report.entries[2].topModel, "gpt-5.5")
        XCTAssertEqual(report.topModel, "gpt-5.5")
        XCTAssertEqual(report.windowCostUSD, 12.0, accuracy: 1e-9)
    }

    func testCombinedReportGivesEveryProviderItsOwnSegment() throws {
        let dayKey = "2026-06-24"
        let claude: DayModelBuckets = [dayKey: ["claude-fable-5": ModelTokenTotals(
            input: 100, output: 50, costNanos: 3_000_000_000, requestCount: 1, pricedCount: 1)]]
        let codex: DayModelBuckets = [dayKey: ["gpt-5.5": ModelTokenTotals(
            input: 200, output: 80, costNanos: 2_000_000_000, requestCount: 1, pricedCount: 1)]]
        let devin: DayModelBuckets = [dayKey: ["swe-1-7": ModelTokenTotals(
            input: 300, output: 90, costNanos: 1_000_000_000, requestCount: 1, pricedCount: 1)]]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.combinedAcrossProviders(
            [(.claude, claude), (.codex, codex), (.devin, devin)],
            windowStart: day(dayKey), today: day(dayKey), calendar: cal)

        let entry = try XCTUnwrap(report.entries.last)
        XCTAssertEqual(entry.segments.map(\.models), [["claude"], ["codex"], ["devin"]])
        XCTAssertEqual(try XCTUnwrap(entry.segments.last).costUSD, 1.0, accuracy: 1e-9)
        XCTAssertEqual(report.windowCostUSD, 6.0, accuracy: 1e-9)
    }

    func testCombinedReportStacksSeriesInTheGivenOrder() throws {
        let dayKey = "2026-06-24"
        let work: DayModelBuckets = [dayKey: ["claude-opus-4": ModelTokenTotals(
            input: 100, output: 50, costNanos: 2_000_000_000, requestCount: 1, pricedCount: 1)]]
        let personal: DayModelBuckets = [dayKey: ["claude-opus-4": ModelTokenTotals(
            input: 100, output: 50, costNanos: 5_000_000_000, requestCount: 1, pricedCount: 1)]]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.combined(
            [(key: "/Users/someone/.claude", buckets: work), (key: "/Users/someone/.claude-personal", buckets: personal)],
            provider: .claude, windowStart: day(dayKey), today: day(dayKey), calendar: cal)

        let entry = try XCTUnwrap(report.entries.last)
        XCTAssertEqual(entry.segments.map(\.models), [["/Users/someone/.claude"], ["/Users/someone/.claude-personal"]])
    }

    func testCombinedReportTotalsEverySeriesSpend() {
        let dayKey = "2026-06-24"
        let work: DayModelBuckets = [dayKey: ["claude-opus-4": ModelTokenTotals(
            input: 100, output: 50, costNanos: 2_000_000_000, requestCount: 1, pricedCount: 1)]]
        let personal: DayModelBuckets = [dayKey: ["claude-sonnet-4": ModelTokenTotals(
            input: 100, output: 50, costNanos: 5_000_000_000, requestCount: 1, pricedCount: 1)]]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.combined(
            [(key: "work", buckets: work), (key: "personal", buckets: personal)],
            provider: .claude, windowStart: day(dayKey), today: day(dayKey), calendar: cal)

        XCTAssertEqual(report.windowCostUSD, 7.0, accuracy: 1e-9)
    }

    func testMergedBucketsAddUpTheSameModelOnTheSameDay() {
        let dayKey = "2026-06-24"
        let work: DayModelBuckets = [dayKey: ["claude-opus-4": ModelTokenTotals(input: 100, costNanos: 2_000, requestCount: 1)]]
        let personal: DayModelBuckets = [dayKey: ["claude-opus-4": ModelTokenTotals(input: 40, costNanos: 5_000, requestCount: 2)]]

        let merged = DailyCostReport.merged([work, personal])

        XCTAssertEqual(merged, [dayKey: ["claude-opus-4": ModelTokenTotals(input: 140, costNanos: 7_000, requestCount: 3)]])
    }

    @MainActor
    func testHoveringLateInADaysBarPicksThatDay() {
        let expectedDay = "2026-06-22"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.make(
            provider: .claude, buckets: [:],
            windowStart: day("2026-06-20"), today: day("2026-06-24"), calendar: cal)
        let lateInTheDay = day(expectedDay).addingTimeInterval(20 * 60 * 60)

        XCTAssertEqual(CostDashboardView.entry(at: lateInTheDay, in: report.entries)?.day, expectedDay)
    }

    func testTodayTokensAreZeroWhenTodayHasNoActivity() {
        var buckets: DayModelBuckets = [:]
        buckets["2026-06-24"] = ["gpt-5.5": ModelTokenTotals(
            input: 300, output: 100, costNanos: 9_000_000_000, requestCount: 2, pricedCount: 2)]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let report = DailyCostReport.make(
            provider: .codex, buckets: buckets,
            windowStart: day("2026-06-20"), today: day("2026-06-25"), calendar: cal)

        XCTAssertEqual(report.todayCostUSD, 0, accuracy: 1e-9)
        XCTAssertEqual(report.todayTokens, 0)
    }
}
