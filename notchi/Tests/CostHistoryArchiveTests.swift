import XCTest
@testable import notchi

final class CostHistoryArchiveTests: XCTestCase {
    private static let today = "2026-06-30"
    private static let yesterday = "2026-06-29"
    private static let windowStartDay = "2026-06-01"
    private static let beforeTheWindow = "2026-03-15"

    private static func spend(requests: Int, costNanos: Int = 1_000) -> [String: ModelTokenTotals] {
        ["claude-opus-5-5": ModelTokenTotals(input: 10, costNanos: costNanos, requestCount: requests, pricedCount: requests)]
    }

    private static func unpricedSpend(requests: Int) -> [String: ModelTokenTotals] {
        ["claude-opus-5-5": ModelTokenTotals(input: 10, requestCount: requests)]
    }

    private func update(_ archive: inout CostHistoryArchive, with recentDays: DayModelBuckets,
                        windowStartDay: String = windowStartDay, today: String = today, priceList: String = "prices",
                        countingVersion: Int = 4, everyLog: DayModelBuckets? = [:]) {
        archive.update(with: recentDays, windowStartDay: windowStartDay, today: today, priceList: priceList,
                       countingVersion: countingVersion) { everyLog }
    }

    /// How many of the updates scan every log, one update per price list.
    private func fullScans(finding olderDays: DayModelBuckets, withPriceLists priceLists: [String]) -> Int {
        var archive = CostHistoryArchive()
        var count = 0
        for priceList in priceLists {
            archive.update(with: [:], windowStartDay: Self.windowStartDay, today: Self.today, priceList: priceList) {
                count += 1
                return olderDays
            }
        }
        return count
    }

    func testDaysOlderThanTheWindowComeFromEveryLogOnTheFirstUpdate() {
        let expected: DayModelBuckets = [
            Self.beforeTheWindow: Self.spend(requests: 5), Self.yesterday: Self.spend(requests: 2),
        ]
        var archive = CostHistoryArchive()

        update(&archive, with: [Self.yesterday: Self.spend(requests: 2)], everyLog: expected)

        XCTAssertEqual(archive.buckets, expected)
    }

    func testEveryLogIsScannedOnlyOnceWhileUpdatesKeepComing() {
        var archive = CostHistoryArchive()
        var fullScans = 0
        for day in ["2026-06-30", "2026-07-01", "2026-07-02"] {
            archive.update(with: [:], windowStartDay: Self.windowStartDay, today: day, priceList: "prices") {
                fullScans += 1
                return [:]
            }
        }

        XCTAssertEqual(fullScans, 1)
    }

    func testPuttingOffTheFullScanLeavesItForTheNextUpdate() {
        let olderDays: DayModelBuckets = [Self.beforeTheWindow: Self.spend(requests: 5)]
        var archive = CostHistoryArchive()
        update(&archive, with: [:], everyLog: nil)

        update(&archive, with: [:], everyLog: olderDays)

        XCTAssertEqual(archive.buckets, olderDays)
    }

    func testDaysMissedWhileNotRunningForOverAWindowComeFromEveryLog() {
        let missedDay = "2026-07-20"
        var archive = CostHistoryArchive()
        update(&archive, with: [:])

        update(&archive, with: [:], windowStartDay: "2026-09-01", today: "2026-09-30",
               everyLog: [missedDay: Self.spend(requests: 3)])

        XCTAssertEqual(archive.buckets, [missedDay: Self.spend(requests: 3)])
    }

    func testPastDayKeepsItsTotalAfterItsLogsAreDeleted() {
        let expected: DayModelBuckets = [Self.yesterday: Self.spend(requests: 9)]
        var archive = CostHistoryArchive()
        update(&archive, with: expected)

        update(&archive, with: [Self.yesterday: Self.spend(requests: 2)])

        XCTAssertEqual(archive.buckets, expected)
    }

    /// An update from a version without this history: its cache still counts logs that are gone by now.
    func testFirstUpdateKeepsRecentDaysWhoseLogsAreAlreadyDeleted() {
        let stillInTheCache: DayModelBuckets = [Self.yesterday: Self.spend(requests: 9)]
        var archive = CostHistoryArchive()

        update(&archive, with: stillInTheCache, everyLog: [Self.yesterday: Self.spend(requests: 2)])

        XCTAssertEqual(archive.buckets, stillInTheCache)
    }

    func testFullScanDoesNotLowerTodayWhenTodaysLogsAreAlreadyDeleted() {
        let stillInTheCache: DayModelBuckets = [Self.today: Self.spend(requests: 9)]
        var archive = CostHistoryArchive()

        update(&archive, with: stillInTheCache, everyLog: [Self.today: Self.spend(requests: 2)])

        XCTAssertEqual(archive.buckets, stillInTheCache)
    }

    func testPastDayTakesTheLatestPriceWhenItsRequestsAreUnchanged() {
        let repriced: DayModelBuckets = [Self.yesterday: Self.spend(requests: 9, costNanos: 2_000)]
        var archive = CostHistoryArchive()
        update(&archive, with: [Self.yesterday: Self.spend(requests: 9, costNanos: 1_000)])

        update(&archive, with: repriced)

        XCTAssertEqual(archive.buckets, repriced)
    }

    func testTodayKeepsItsTotalAfterItsLogsAreDeleted() {
        let expected: DayModelBuckets = [Self.today: Self.spend(requests: 9)]
        var archive = CostHistoryArchive()
        update(&archive, with: expected)

        update(&archive, with: [Self.today: Self.spend(requests: 2)])

        XCTAssertEqual(archive.buckets, expected)
    }

    func testCorrectedCountsReplaceInflatedOnesAfterACountingFix() {
        let recounted: DayModelBuckets = [Self.yesterday: Self.spend(requests: 5)]
        var archive = CostHistoryArchive()
        update(&archive, with: [Self.yesterday: Self.spend(requests: 9)])

        update(&archive, with: recounted, countingVersion: 5)

        XCTAssertEqual(archive.buckets, recounted)
    }

    func testCountingFixKeepsTheDaysItCannotCountAgain() {
        let logDeleted = "2026-06-10"
        let expected: DayModelBuckets = [
            Self.beforeTheWindow: Self.spend(requests: 5), logDeleted: Self.spend(requests: 3), Self.yesterday: Self.spend(requests: 2),
        ]
        var archive = CostHistoryArchive()
        update(&archive, with: [logDeleted: Self.spend(requests: 3), Self.yesterday: Self.spend(requests: 9)],
               everyLog: [Self.beforeTheWindow: Self.spend(requests: 5)])

        update(&archive, with: [Self.yesterday: Self.spend(requests: 2)], countingVersion: 5)

        XCTAssertEqual(archive.buckets, expected)
    }

    func testOlderDaysWithoutAPriceAreScannedAgainWhenThePriceListChanges() {
        let withoutAPrice: DayModelBuckets = [Self.beforeTheWindow: Self.unpricedSpend(requests: 5)]

        XCTAssertEqual(fullScans(finding: withoutAPrice, withPriceLists: ["bundled", "bundled", "downloaded"]), 2)
    }

    func testOlderDaysWithAPriceAreNotScannedAgainWhenThePriceListChanges() {
        let priced: DayModelBuckets = [Self.beforeTheWindow: Self.spend(requests: 5)]

        XCTAssertEqual(fullScans(finding: priced, withPriceLists: ["bundled", "downloaded"]), 1)
    }

    func testPricedDayIsNotReplacedByTheSameDayWithoutAPrice() {
        let priced: DayModelBuckets = [Self.yesterday: Self.spend(requests: 9)]
        var archive = CostHistoryArchive()
        update(&archive, with: priced)

        update(&archive, with: [Self.yesterday: Self.unpricedSpend(requests: 9)])

        XCTAssertEqual(archive.buckets, priced)
    }

    func testSavedHistoryLoadsUnchanged() throws {
        let url = try temporaryFolder().appendingPathComponent("history.json")
        var archive = CostHistoryArchive()
        update(&archive, with: [Self.yesterday: Self.spend(requests: 2)], everyLog: [Self.beforeTheWindow: Self.spend(requests: 5)])
        CostUsageCacheStore.save(archive, to: url)

        XCTAssertEqual(CostHistoryFile.load(from: url), archive)
    }

    func testUnreadableHistoryIsSetAsideInsteadOfOverwritten() throws {
        let folder = try temporaryFolder()
        let url = folder.appendingPathComponent("history.json")
        let unreadable = Data("not a history".utf8)
        try unreadable.write(to: url)

        let loaded: CostHistoryArchive? = CostHistoryFile.load(from: url)
        CostUsageCacheStore.save(loaded ?? CostHistoryArchive(), to: url)

        let setAside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != url.lastPathComponent }
        XCTAssertEqual(try setAside.map { try Data(contentsOf: $0) }, [unreadable])
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CostHistory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
