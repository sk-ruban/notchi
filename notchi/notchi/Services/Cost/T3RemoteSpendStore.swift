import Foundation
import os

/// What agents spent on another Mac, kept for good: T3 Code there forgets a day after about three months.
nonisolated struct T3RemoteSpendLedger: Codable, Equatable, Sendable {
    nonisolated struct FolderSpend: Codable, Equatable, Sendable {
        var buckets: DayModelBuckets = [:]
        /// The last day T3 Code counted all of the folder on. That day itself may have gone on after the count.
        var countedOn: String?
    }

    static let currentVersion = 1
    /// How far back the agents' logs reach for sure: Claude Code deletes its own after a month.
    private static let recountableDays = CostHistoryStore.defaultWindowDays

    var version = Self.currentVersion
    /// The T3 Code installation the spend belongs to.
    var owner: String?
    /// Saved too, so the spend stays with its account while the other Mac is away.
    var claudeAccounts: [T3RemoteClaudeAccount] = []
    private var folders: [T3RemoteSpend.Folder: FolderSpend] = [:]
    /// The folders T3 Code counted last. One is left out once "Show in Usage" is turned off for its agent.
    private(set) var countedFolders: Set<T3RemoteSpend.Folder> = []

    mutating func record(_ spend: T3RemoteSpend, now: Date, calendar: Calendar) {
        // T3 Code can count the last month again from the agents' logs, so its count stands for those days. That
        // also puts them right after a trip, when it sorts them into the new time zone's days.
        let recountableFrom = DailyCostReport.windowStartDay(days: Self.recountableDays, today: now, calendar: calendar)
        for (folder, buckets) in spend.buckets {
            var saved = folders[folder] ?? FolderSpend()
            // An older day is settled once it was counted in full: T3 Code may have lost some of its logs since.
            let unsettledFrom = min(saved.countedOn ?? "", recountableFrom)
            let days = buckets.compactMap { day, models in
                Self.dayKey(ofGregorianDay: day, calendar: calendar).map { ($0, models) }
            }.filter { $0.0 >= unsettledFrom }
            if !spend.incompleteFolders.contains(folder) {
                saved.buckets = saved.buckets.filter { $0.key < recountableFrom }
                saved.countedOn = DailyCostReport.dayKey(now, calendar: calendar)
            }
            saved.buckets.merge(days, uniquingKeysWith: CostHistoryArchive.fuller)
            folders[folder] = saved
        }
        countedFolders = Set(spend.buckets.keys)
    }

    func buckets(of provider: CostProvider, in isIncluded: (String) -> Bool = { _ in true }) -> DayModelBuckets {
        DailyCostReport.merged(folders.compactMap { folder, spend in
            folder.provider == provider && countedFolders.contains(folder) && isIncluded(folder.path) ? spend.buckets : nil
        })
    }

    /// notchi names days in the Mac's own calendar, which isn't always the Gregorian one.
    private static func dayKey(ofGregorianDay day: String, calendar: Calendar) -> String? {
        var calendar = calendar
        calendar.timeZone = .gmt
        return (try? Date(day, strategy: .iso8601.year().month().day())).map { DailyCostReport.dayKey($0, calendar: calendar) }
    }
}

/// Keeps the ledger on disk, and hands its buckets to the cost stores' background scans.
nonisolated final class T3RemoteSpendStore: Sendable {
    static let shared = T3RemoteSpendStore(url: CostHistoryStore.historyURL("t3-code.json"))

    private let url: URL
    /// nil until first read from disk.
    private let ledger = OSAllocatedUnfairLock<T3RemoteSpendLedger?>(initialState: nil)

    init(url: URL) {
        self.url = url
    }

    var codexBuckets: DayModelBuckets {
        withLedger { $0.buckets(of: .codex) }
    }

    var countedFolders: Set<T3RemoteSpend.Folder> {
        withLedger { $0.countedFolders }
    }

    func claudeBuckets(ofAccount id: String) -> DayModelBuckets {
        claudeBuckets { $0.id == id }
    }

    /// The other Mac's part of an account this Mac uses too.
    func claudeBuckets(sharedWithLocalAccount key: String) -> DayModelBuckets {
        claudeBuckets { $0.localAccountKey == key }
    }

    private func claudeBuckets(_ isIncluded: @Sendable (T3RemoteClaudeAccount) -> Bool) -> DayModelBuckets {
        withLedger { ledger in
            let folders = ledger.claudeAccounts.filter(isIncluded).reduce(into: Set<String>()) { $0.formUnion($1.folders) }
            return ledger.buckets(of: .claude, in: folders.contains)
        }
    }

    /// Starts over when the spend belongs to another T3 Code. Returns the accounts it was last sorted into.
    @concurrent
    func open(owner: String) async -> [T3RemoteClaudeAccount] {
        update { ledger in
            guard ledger.owner != owner else { return }
            ledger = T3RemoteSpendLedger()
            ledger.owner = owner
        }
        return withLedger { $0.claudeAccounts }
    }

    /// Returns whether anything changed. An answer that comes in after its Mac was disconnected is dropped.
    @concurrent
    func record(_ spend: T3RemoteSpend, owner: String, calendar: Calendar) async -> Bool {
        update { ledger in
            guard ledger.owner == owner else { return }
            ledger.record(spend, now: Date(), calendar: calendar)
        }
    }

    func setClaudeAccounts(_ accounts: [T3RemoteClaudeAccount]) {
        update { $0.claudeAccounts = accounts }
    }

    func clear() {
        update { $0 = T3RemoteSpendLedger() }
    }

    @discardableResult
    private func update(_ change: @Sendable (inout T3RemoteSpendLedger) -> Void) -> Bool {
        withLedger { ledger in
            let saved = ledger
            change(&ledger)
            guard ledger != saved else { return false }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(ledger).write(to: url, options: .atomic)
            return true
        }
    }

    private func withLedger<Result: Sendable>(_ body: @Sendable (inout T3RemoteSpendLedger) -> Result) -> Result {
        ledger.withLock { stored in
            var current = stored ?? CostHistoryFile.load(from: url) { $0.version == T3RemoteSpendLedger.currentVersion }
                ?? T3RemoteSpendLedger()
            defer { stored = current }
            return body(&current)
        }
    }
}
