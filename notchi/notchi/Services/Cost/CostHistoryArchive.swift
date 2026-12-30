import Foundation

/// Daily totals kept for good. The logs can't rebuild them all: Claude Code deletes its own after 30 days.
nonisolated struct CostHistoryArchive: Codable, Equatable, Sendable {
    private(set) var buckets: DayModelBuckets = [:]
    var timeZones = SpendTimeZones()
    /// How the recent days were counted; see `CostUsageCache.version(for:)`.
    private var countingVersion: Int?
    /// The day of the latest update that left no log out.
    private var caughtUpDay: String?
    /// The price list of the latest full scan, if it had no price for some of the older usage.
    private var priceListWithGaps: String?

    init() {}

    /// Takes over the days a version without this history left in its cache. Some may exist nowhere else:
    /// they can be older than the window by now, or their logs gone.
    init(continuing cache: CostUsageCache) {
        buckets = cache.buckets
        countingVersion = cache.version
        if let timeZoneIdentifier = cache.timeZoneIdentifier {
            timeZones.move(to: timeZoneIdentifier, from: .distantPast)
        }
    }

    /// Adds the days a scan of the recent window found. When older logs may hold days that are missing here,
    /// or the price list has changed since it left some without a price, it adds what `scanEveryLog` finds
    /// too; returning nil there puts that off until a later update.
    mutating func update(with recentDays: DayModelBuckets, windowStartDay: String, today: String, priceList: String,
                         countingVersion: Int = CostUsageCache.currentVersion, scanEveryLog: () -> DayModelBuckets?) {
        if self.countingVersion != countingVersion {
            // Counts made differently can't be compared, so recent days take the new one. Older days keep
            // theirs, as the logs to count them again may be gone.
            for day in recentDays.keys { buckets[day] = nil }
            self.countingVersion = countingVersion
        }
        add(recentDays)

        let isCaughtUp = (caughtUpDay ?? "") >= windowStartDay && (priceListWithGaps ?? priceList) == priceList
        if !isCaughtUp {
            guard let everyDay = scanEveryLog() else { return }
            add(everyDay)
            let hasGaps = everyDay.contains { day, models in
                day < windowStartDay && models.values.contains { $0.pricedCount < $0.requestCount }
            }
            priceListWithGaps = hasGaps ? priceList : nil
        }
        caughtUpDay = today
    }

    private mutating func add(_ scanned: DayModelBuckets) {
        buckets.merge(scanned, uniquingKeysWith: Self.fuller)
    }

    /// A day keeps the count that found more requests, since a log deleted later only makes a scan find fewer,
    /// and then the one that priced more of them. A tie goes to the scan, which has the latest prices.
    static func fuller(
        saved savedModels: [String: ModelTokenTotals], scanned scannedModels: [String: ModelTokenTotals]
    ) -> [String: ModelTokenTotals] {
        let saved = savedModels.values.reduce(ModelTokenTotals(), +)
        let scanned = scannedModels.values.reduce(ModelTokenTotals(), +)
        return (saved.requestCount, saved.pricedCount) > (scanned.requestCount, scanned.pricedCount)
            ? savedModels : scannedModels
    }
}

nonisolated enum CostHistoryFile {
    /// Nil when there is no usable file. One that can't be used is set aside instead of overwritten, as its
    /// days may exist nowhere else.
    static func load<Contents: Decodable>(from url: URL, isUsable: (Contents) -> Bool = { _ in true }) -> Contents? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let data = try? Data(contentsOf: url), let contents = try? JSONDecoder().decode(Contents.self, from: data),
           isUsable(contents) {
            return contents
        }
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("unreadable-\(UUID().uuidString)"))
        return nil
    }
}
