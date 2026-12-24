import Foundation
import Observation
import os

/// Spend that no log on this Mac records, such as Devin's cloud sessions.
nonisolated struct AdditionalSpend: Sendable {
    let buckets: @Sendable () -> DayModelBuckets
    /// Distinct sessions that spent on or after the given day.
    let sessionCount: @Sendable (_ sinceDay: String) -> Int
}

@MainActor
@Observable
final class CostHistoryStore {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    nonisolated static let defaultWindowDays = 30

    private(set) var report: DailyCostReport?
    private(set) var buckets: DayModelBuckets = [:]
    private(set) var isScanning = false
    private(set) var lastScan: Date?

    let windowDays: Int
    let calendar: Calendar
    private let provider: CostProvider
    private let scanProvider: @Sendable (Date) async -> DayModelBuckets
    private var timer: Timer?
    private let refreshInterval: TimeInterval = 90
    // Lets macOS coalesce the wakeup with other timers; scans need no precise timing.
    private let refreshTolerance: TimeInterval = 15
    private let hourlyRetryInterval: TimeInterval = 60 * 60
    private let dailyRetryInterval: TimeInterval = 24 * 60 * 60
    // A model still missing after this is likely one models.dev never lists, such as one behind a proxy.
    private let newModelPeriod: TimeInterval = 24 * 60 * 60
    private let pricingCatalog: PricingCatalog?
    private let pricingClock: PricingRefreshClock
    private let windowSessionCount: (@Sendable (String) -> Int)?
    private var needsRescan = false

    init(windowDays: Int = defaultWindowDays, calendar: Calendar = .autoupdatingCurrent, provider: CostProvider = .claude,
         scanProvider: @escaping @Sendable (Date) async -> DayModelBuckets) {
        self.windowDays = windowDays
        self.calendar = calendar
        self.provider = provider
        self.scanProvider = scanProvider
        self.pricingCatalog = nil
        self.pricingClock = PricingRefreshClock()
        self.windowSessionCount = nil
    }

    convenience init(windowDays: Int = defaultWindowDays, calendar: Calendar = .autoupdatingCurrent,
                     provider: CostProvider = .claude,
                     pricing: PricingCatalog,
                     pricingClock: PricingRefreshClock = PricingRefreshClock(),
                     projectsRoots: [URL],
                     cacheURL: URL,
                     additionalSpend: AdditionalSpend? = nil) {
        let scan = Self.makeScan(provider: provider, projectsRoots: projectsRoots,
                                 pricing: pricing, windowDays: windowDays, calendar: calendar)
        // Only this store uses its cache file, so after the first load it keeps the latest cache in memory,
        // along with the copy last written, to write the file only when the two differ.
        let caches = OSAllocatedUnfairLock<(latest: CostUsageCache, saved: CostUsageCache)?>(initialState: nil)
        self.init(windowDays: windowDays, calendar: calendar, provider: provider, pricingCatalog: pricing,
                  pricingClock: pricingClock, windowSessionCount: additionalSpend?.sessionCount) { now in
            await Task.detached(priority: .utility) {
                let sig = pricing.signature()
                let timeZoneID = calendar.timeZone.identifier
                let (latest, saved) = caches.withLock { $0 } ?? {
                    let loaded = CostUsageCacheStore.load(url: cacheURL)
                    return (loaded, loaded)
                }()
                var scanned = scan(latest.reconciled(withPricingSignature: sig, timeZoneIdentifier: timeZoneID), now)
                scanned.pricingSignature = sig
                scanned.timeZoneIdentifier = timeZoneID
                let updated = scanned
                let isSaved = updated == saved || CostUsageCacheStore.save(updated, to: cacheURL)
                caches.withLock { $0 = (updated, isSaved ? updated : saved) }
                // Added after the cache, which holds only the scan.
                guard let additional = additionalSpend?.buckets(), !additional.isEmpty else { return updated.buckets }
                return DailyCostReport.merged([updated.buckets, additional])
            }.value
        }
    }

    private static func makeScan(provider: CostProvider, projectsRoots: [URL], pricing: PricingCatalog,
                                 windowDays: Int, calendar: Calendar) -> @Sendable (CostUsageCache, Date) -> CostUsageCache {
        switch provider {
        case .claude:
            let scanner = ClaudeCostScanner(projectsRoots: projectsRoots, pricing: pricing,
                                            windowDays: windowDays, calendar: calendar)
            return { scanner.scan(cache: $0, now: $1) }
        case .codex:
            let scanner = CodexCostScanner(projectsRoots: projectsRoots, pricing: pricing,
                                           windowDays: windowDays, calendar: calendar)
            return { scanner.scan(cache: $0, now: $1) }
        case .devin:
            let databaseURL = (projectsRoots.first ?? homeURL(".local/share/devin/cli"))
                .appendingPathComponent("sessions.db")
            let scanner = DevinCostScanner(databaseURL: databaseURL, pricing: pricing,
                                           windowDays: windowDays, calendar: calendar)
            return { scanner.scan(cache: $0, now: $1) }
        }
    }

    init(windowDays: Int, calendar: Calendar, provider: CostProvider, pricingCatalog: PricingCatalog,
         pricingClock: PricingRefreshClock = PricingRefreshClock(),
         windowSessionCount: (@Sendable (String) -> Int)? = nil,
         scanProvider: @escaping @Sendable (Date) async -> DayModelBuckets) {
        self.windowDays = windowDays
        self.calendar = calendar
        self.provider = provider
        self.scanProvider = scanProvider
        self.pricingCatalog = pricingCatalog
        self.pricingClock = pricingClock
        self.windowSessionCount = windowSessionCount
    }

    func start() {
        guard timer == nil else { return }
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        timer?.tolerance = refreshTolerance
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() async {
        let now = Date()
        guard let buckets = await scanAndPublish(),
              let catalog = pricingCatalog, catalog.canRefreshFromNetwork else { return }
        let unpricedModels = Self.unpricedModels(in: buckets)
        guard shouldRefreshPricing(unpricedModels: unpricedModels, now: now) else { return }
        // The fetch runs outside isScanning so a slow models.dev never blocks timer scans.
        pricingClock.lastRefresh = now
        let isRefreshed = await catalog.refreshFromNetwork()
        pricingClock.didLastRefreshFail = !isRefreshed
        if isRefreshed {
            pricingClock.unlistedSince.merge(unpricedModels.map { ($0, now) }) { first, _ in first }
        }
        await scanAndPublish(rescanIfBusy: true)
    }

    /// Overlapping timer ticks are dropped. The post-fetch call instead makes a running scan
    /// go once more, so a scan that began before new pricing arrived is never the last one published.
    @discardableResult
    private func scanAndPublish(rescanIfBusy: Bool = false) async -> DayModelBuckets? {
        if isScanning {
            if rescanIfBusy { needsRescan = true }
            return nil
        }
        isScanning = true
        defer { isScanning = false }
        var buckets: DayModelBuckets
        repeat {
            needsRescan = false
            let now = Date()
            buckets = await scanProvider(now)
            publish(buckets, now: now)
        } while needsRescan
        return buckets
    }

    private func publish(_ buckets: DayModelBuckets, now: Date) {
        let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1),
                                        to: calendar.startOfDay(for: now))!
        self.buckets = buckets
        var report = DailyCostReport.make(
            provider: provider, buckets: buckets,
            windowStart: windowStart, today: now, calendar: calendar)
        report.windowSessionCount = windowSessionCount?(DailyCostReport.dayKey(windowStart, calendar: calendar))
        self.report = report
        lastScan = now
    }

    /// Fetches once at launch. After that, a model that is still unpriced is retried hourly until a day
    /// after the first successful fetch that didn't list it, then daily. A failed fetch is retried hourly too.
    private func shouldRefreshPricing(unpricedModels: Set<String>, now: Date) -> Bool {
        guard let lastPricingRefresh = pricingClock.lastRefresh else { return true }
        guard !unpricedModels.isEmpty else { return false }
        let hasNewModel = unpricedModels.contains { model in
            guard let unlistedSince = pricingClock.unlistedSince[model] else { return true }
            return now.timeIntervalSince(unlistedSince) < newModelPeriod
        }
        return now.timeIntervalSince(lastPricingRefresh)
            >= (hasNewModel || pricingClock.didLastRefreshFail ? hourlyRetryInterval : dailyRetryInterval)
    }

    private static func unpricedModels(in buckets: DayModelBuckets) -> Set<String> {
        Set(buckets.values.flatMap { models in
            models.filter { $0.value.pricedCount < $0.value.requestCount }.keys
        })
    }
}

// MARK: - Shared singletons

extension CostHistoryStore {
    /// One price list for every Claude account's store.
    static let claudePricing = pricingCatalog(for: .claude)
    private static let claudePricingClock = PricingRefreshClock(unlistedSinceKey: "claudeModelsUnlistedSince")

    static let shared = makeStore(
        provider: .claude, pricing: claudePricing, pricingClock: claudePricingClock,
        projectsRoots: [homeURL(".claude/projects")], cacheFile: "claude.json")

    /// The folder the shared Claude store reads, so the account store can reuse it for that account.
    static let sharedClaudeDirectory = homeURL(".claude")

    /// Another Claude account's spend, read from its own config folder.
    static func claudeAccountStore(projectsRoot: URL, cacheFile: String) -> CostHistoryStore {
        makeStore(provider: .claude, pricing: claudePricing, pricingClock: claudePricingClock,
                  projectsRoots: [projectsRoot], cacheFile: cacheFile)
    }

    static let sharedCodex = makeStore(
        provider: .codex, pricing: pricingCatalog(for: .codex),
        pricingClock: PricingRefreshClock(unlistedSinceKey: "codexModelsUnlistedSince"),
        projectsRoots: [homeURL(".codex/sessions"), homeURL(".codex/archived_sessions")],
        cacheFile: "codex.json")

    static let sharedDevin = makeStore(
        provider: .devin, pricing: pricingCatalog(for: .devin),
        projectsRoots: [homeURL(".local/share/devin/cli")],
        cacheFile: "devin.json",
        additionalSpend: AdditionalSpend(
            buckets: { DevinCloudSpendStore.shared.buckets },
            sessionCount: { DevinCloudSpendStore.shared.sessionCount(since: $0) }))

    private static func homeURL(_ sub: String) -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(sub, isDirectory: true)
    }

    nonisolated static func cacheURL(_ file: String) -> URL {
        if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            return cachesDir.appendingPathComponent("CostUsage/\(file)")
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".notchi/CostUsage/\(file)")
    }

    private static func pricingCatalog(for config: ProviderConfig) -> PricingCatalog {
        PricingCatalog(config: config, fallbackBundle: .main, snapshotURL: PricingCatalog.defaultSnapshotURL(for: config))
    }

    private static func makeStore(provider: CostProvider, pricing: PricingCatalog,
                                  pricingClock: PricingRefreshClock = PricingRefreshClock(),
                                  projectsRoots: [URL], cacheFile: String,
                                  additionalSpend: AdditionalSpend? = nil) -> CostHistoryStore {
        CostHistoryStore(provider: provider, pricing: pricing, pricingClock: pricingClock,
                         projectsRoots: projectsRoots, cacheURL: cacheURL(cacheFile),
                         additionalSpend: additionalSpend)
    }
}

/// When a price list was last fetched. Stores sharing a price list share one, so it downloads once.
@MainActor
final class PricingRefreshClock {
    var lastRefresh: Date?
    var didLastRefreshFail = false
    /// When a successful fetch first left each model unpriced. Saved, so a relaunch doesn't make a model new again.
    var unlistedSince: [String: Date] {
        didSet {
            guard let unlistedSinceKey, unlistedSince != oldValue else { return }
            defaults.set(unlistedSince, forKey: unlistedSinceKey)
        }
    }
    private let unlistedSinceKey: String?
    // UserDefaults is thread-safe but not marked Sendable.
    nonisolated(unsafe) private let defaults: UserDefaults

    /// Without a key, nothing is saved.
    // Default arguments are evaluated outside the main actor.
    nonisolated init(unlistedSinceKey: String? = nil, defaults: UserDefaults = .standard) {
        self.unlistedSinceKey = unlistedSinceKey
        self.defaults = defaults
        unlistedSince = unlistedSinceKey.flatMap { defaults.dictionary(forKey: $0) as? [String: Date] } ?? [:]
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}
}
