import Foundation
import Observation
import os

/// Spend that no log on this Mac records, such as Devin's cloud sessions or another Mac's agents.
nonisolated struct AdditionalSpend: Sendable {
    let buckets: @Sendable () -> DayModelBuckets
    /// Distinct sessions that spent from the first day through the last, where the spend comes per session.
    var sessionCount: (@Sendable (_ firstDay: String, _ lastDay: String) -> Int)?
}

@MainActor
@Observable
final class CostHistoryStore {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    /// How many days every scan covers. Older days come from the saved history.
    nonisolated static let defaultWindowDays = 30
    // Further back than any log goes.
    nonisolated private static let everyLogDays = 100 * 365

    /// Every day on record, however long ago.
    private(set) var buckets: DayModelBuckets = [:]
    private var reports: [CostWindow: DailyCostReport] = [:]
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
    private let sessionCount: (@Sendable (String, String) -> Int)?
    private var needsRescan = false

    init(windowDays: Int = defaultWindowDays, calendar: Calendar = .autoupdatingCurrent, provider: CostProvider = .claude,
         scanProvider: @escaping @Sendable (Date) async -> DayModelBuckets) {
        self.windowDays = windowDays
        self.calendar = calendar
        self.provider = provider
        self.scanProvider = scanProvider
        self.pricingCatalog = nil
        self.pricingClock = PricingRefreshClock()
        self.sessionCount = nil
    }

    convenience init(windowDays: Int = defaultWindowDays, calendar: Calendar = .autoupdatingCurrent,
                     provider: CostProvider = .claude,
                     pricing: PricingCatalog,
                     pricingClock: PricingRefreshClock = PricingRefreshClock(),
                     projectsRoots: [URL],
                     cacheURL: URL,
                     historyURL: URL,
                     additionalSpend: AdditionalSpend? = nil) {
        let scan = Self.makeScan(provider: provider, projectsRoots: projectsRoots,
                                 pricing: pricing, windowDays: windowDays, calendar: calendar)
        let scanEveryLog = Self.makeScan(provider: provider, projectsRoots: projectsRoots,
                                         pricing: pricing, windowDays: Self.everyLogDays, calendar: calendar)
        let countingVersion = CostUsageCache.version(for: provider)
        // Only this store uses its files, so after the first load it keeps their latest contents in memory,
        // along with the copies last written, to write a file only when the two differ.
        let states = OSAllocatedUnfairLock<(latest: ScanState, saved: ScanState)?>(initialState: nil)
        self.init(windowDays: windowDays, calendar: calendar, provider: provider, pricingCatalog: pricing,
                  pricingClock: pricingClock, sessionCount: additionalSpend?.sessionCount) { now in
            await Task.detached(priority: .utility) {
                let sig = pricing.signature()
                let timeZoneID = calendar.timeZone.identifier
                let known = states.withLock { $0 }
                var (latest, saved) = known ?? {
                    let cache = CostUsageCacheStore.load(url: cacheURL, version: countingVersion)
                    let history: CostHistoryArchive? = CostHistoryFile.load(from: historyURL)
                    return (ScanState(cache: cache, history: history ?? CostHistoryArchive(continuing: cache)),
                            ScanState(cache: cache, history: history ?? CostHistoryArchive()))
                }()
                // What is already counted keeps its day; anything written since is new.
                latest.history.timeZones.move(to: timeZoneID, from: min(latest.cache.lastLogWrite ?? now, now))
                let timeZones = latest.history.timeZones
                latest.cache = scan(latest.cache.reconciled(withPricingSignature: sig), now, timeZones)
                latest.cache.pricingSignature = sig
                latest.cache.timeZoneIdentifier = timeZoneID
                latest.history.update(
                    with: latest.cache.buckets,
                    windowStartDay: DailyCostReport.windowStartDay(days: windowDays, today: now, calendar: calendar),
                    today: DailyCostReport.dayKey(now, calendar: calendar),
                    priceList: sig, countingVersion: countingVersion) {
                        // Not on the first scan after launch: that keeps the chart from waiting on it, and
                        // prices the older days with the list fetched right after.
                        guard known != nil else { return nil }
                        let everyLog = scanEveryLog(
                            .init(version: countingVersion, files: [:], buckets: [:]), now, timeZones)
                        return everyLog.files.isEmpty ? nil : everyLog.buckets
                    }
                if latest.cache != saved.cache, CostUsageCacheStore.save(latest.cache, to: cacheURL) {
                    saved.cache = latest.cache
                }
                if latest.history != saved.history, CostUsageCacheStore.save(latest.history, to: historyURL) {
                    saved.history = latest.history
                }
                let updated = (latest: latest, saved: saved)
                states.withLock { $0 = updated }
                // Added after the files, which hold only the scan.
                guard let additional = additionalSpend?.buckets(), !additional.isEmpty else { return latest.history.buckets }
                return DailyCostReport.merged([latest.history.buckets, additional])
            }.value
        }
    }

    private nonisolated struct ScanState: Sendable {
        var cache: CostUsageCache
        var history: CostHistoryArchive
    }

    private static func makeScan(provider: CostProvider, projectsRoots: [URL], pricing: PricingCatalog, windowDays: Int,
                                 calendar: Calendar) -> @Sendable (CostUsageCache, Date, SpendTimeZones) -> CostUsageCache {
        switch provider {
        case .claude:
            return { cache, now, timeZones in
                ClaudeCostScanner(projectsRoots: projectsRoots, pricing: pricing, windowDays: windowDays,
                                  calendar: calendar, timeZones: timeZones).scan(cache: cache, now: now)
            }
        case .codex:
            return { cache, now, timeZones in
                CodexCostScanner(projectsRoots: projectsRoots, pricing: pricing, windowDays: windowDays,
                                 calendar: calendar, timeZones: timeZones).scan(cache: cache, now: now)
            }
        case .devin:
            let databaseURL = (projectsRoots.first ?? homeURL(".local/share/devin/cli"))
                .appendingPathComponent("sessions.db")
            return { cache, now, timeZones in
                DevinCostScanner(databaseURL: databaseURL, pricing: pricing, windowDays: windowDays,
                                 calendar: calendar, timeZones: timeZones).scan(cache: cache, now: now)
            }
        }
    }

    init(windowDays: Int, calendar: Calendar, provider: CostProvider, pricingCatalog: PricingCatalog,
         pricingClock: PricingRefreshClock = PricingRefreshClock(),
         sessionCount: (@Sendable (String, String) -> Int)? = nil,
         scanProvider: @escaping @Sendable (Date) async -> DayModelBuckets) {
        self.windowDays = windowDays
        self.calendar = calendar
        self.provider = provider
        self.scanProvider = scanProvider
        self.pricingCatalog = pricingCatalog
        self.pricingClock = pricingClock
        self.sessionCount = sessionCount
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

    /// Nil until the first scan finishes.
    func report(over window: CostWindow) -> DailyCostReport? {
        reports[window]
    }

    func refresh() async {
        let now = Date()
        guard let buckets = await scanAndPublish(),
              let catalog = pricingCatalog, catalog.canRefreshFromNetwork else { return }
        // Once a fetch has succeeded, only recent days count: a model last used before them that it didn't
        // list is likely one models.dev never will.
        let windowStartDay = DailyCostReport.windowStartDay(days: windowDays, today: now, calendar: calendar)
        let unpricedModels = Self.unpricedModels(
            in: pricingClock.didLastRefreshFail ? buckets : buckets.filter { $0.key >= windowStartDay })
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

    /// Counts again because the additional spend changed.
    func refreshAdditionalSpend() async {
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
        self.buckets = buckets
        for window in CostWindow.allCases {
            reports[window] = DailyCostReport.make(
                provider: provider, buckets: buckets,
                windowStart: window.start(today: now, calendar: calendar), today: now, calendar: calendar,
                barUnit: window.barUnit, sessionCount: sessionCount)
        }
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
        projectsRoots: [homeURL(".claude/projects")], cacheFile: "claude.json",
        additionalSpend: otherMacSpend(sharedWithAccount: ClaudeAccountStore.key(for: sharedClaudeDirectory)))

    /// The folder the shared Claude store reads, so the account store can reuse it for that account.
    static let sharedClaudeDirectory = homeURL(".claude")

    /// Another Claude account's spend, read from its own config folder.
    static func claudeAccountStore(accountKey: String, projectsRoot: URL, cacheFile: String) -> CostHistoryStore {
        makeStore(provider: .claude, pricing: claudePricing, pricingClock: claudePricingClock,
                  projectsRoots: [projectsRoot], cacheFile: cacheFile,
                  additionalSpend: otherMacSpend(sharedWithAccount: accountKey))
    }

    private static func otherMacSpend(sharedWithAccount key: String) -> AdditionalSpend {
        AdditionalSpend(buckets: { T3RemoteSpendStore.shared.claudeBuckets(sharedWithLocalAccount: key) })
    }

    static let sharedCodex = makeStore(
        provider: .codex, pricing: pricingCatalog(for: .codex),
        pricingClock: PricingRefreshClock(unlistedSinceKey: "codexModelsUnlistedSince"),
        projectsRoots: [homeURL(".codex/sessions"), homeURL(".codex/archived_sessions")],
        cacheFile: "codex.json",
        additionalSpend: AdditionalSpend(buckets: { T3RemoteSpendStore.shared.codexBuckets }))

    static let sharedDevin = makeStore(
        provider: .devin, pricing: pricingCatalog(for: .devin),
        projectsRoots: [homeURL(".local/share/devin/cli")],
        cacheFile: "devin.json",
        additionalSpend: AdditionalSpend(
            buckets: { DevinCloudSpendStore.shared.buckets },
            sessionCount: { DevinCloudSpendStore.shared.sessionCount(from: $0, through: $1) }))

    private static func homeURL(_ sub: String) -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(sub, isDirectory: true)
    }

    nonisolated static func cacheURL(_ file: String) -> URL {
        if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            return cachesDir.appendingPathComponent("CostUsage/\(file)")
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".notchi/CostUsage/\(file)")
    }

    /// Outside Caches, which macOS and cleanup apps may empty.
    nonisolated static func historyURL(_ file: String) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Notchi/CostHistory/\(file)")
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
                         historyURL: historyURL(cacheFile), additionalSpend: additionalSpend)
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
