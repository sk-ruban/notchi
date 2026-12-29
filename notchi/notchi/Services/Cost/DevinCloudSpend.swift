import Foundation
import os

/// Devin reports a session's cloud spend as a running total. The ledger remembers each total, so
/// what a session adds between two looks lands on the day it was added.
nonisolated struct DevinCloudSpendLedger: Codable, Equatable, Sendable {
    nonisolated struct SessionSpend: Codable, Equatable, Sendable {
        var spendNanos: Int
        /// Sessions not listed for a whole window are forgotten.
        var lastSeenDay: String
        /// The last day the session added spend, so it counts once per day.
        var lastSpendDay: String?
    }

    static let currentVersion = 1
    /// Stands in for the mode of a session Devin gives none, which Devin documents as a research-preview agent.
    /// Shown as "Preview"; it stays "devin" so ledgers already saved keep their buckets.
    static let unknownMode = "devin"
    private static let nanosPerDollar = 1_000_000_000.0
    // Kept to the hour, so a poll that finds nothing new doesn't change the ledger and rewrite its file.
    private static let listTimeGranularity: TimeInterval = 3600

    var version = Self.currentVersion
    var sessions: [String: SessionSpend] = [:]
    /// Spend by day and Devin mode. `requestCount` counts sessions; there are no token counts.
    var buckets: DayModelBuckets = [:]
    /// The Devin user and organization the spend belongs to.
    var owner: String?
    /// When Devin's sessions were last listed, to the hour. A list reaches back from here, so spend
    /// from while notchi wasn't running isn't missed; nil until the first list.
    var lastListedAt: Date?
    /// For each day, how many sessions spent on it, by the day each had last spent before ("" if never).
    /// That counts the distinct sessions in any range of days, even after the sessions are forgotten.
    /// Nil in ledgers saved before it was kept.
    var sessionsByPreviousSpendDay: [String: [String: Int]]?

    /// Sessions that spent between two days, each counted once however many of the days it spent on.
    func sessionCount(from firstDay: String, through lastDay: String) -> Int {
        let isInRange = { (day: String) in day >= firstDay && day <= lastDay }
        let distinct = sessionSpendDays
            .filter { isInRange($0.key) }
            // One that spent on an earlier day in the range is counted there.
            .flatMap { $0.value.filter { $0.key < firstDay }.values }
            .reduce(0, +)
        // Ledgers from before the counts were kept miss a session that spent again after the range.
        let onBusiestDay = buckets
            .filter { isInRange($0.key) }
            .map { $0.value.values.reduce(0) { $0 + $1.requestCount } }
            .max() ?? 0
        return max(distinct, onBusiestDay)
    }

    /// Ledgers from before the counts were kept only know the last day each session spent.
    private var sessionSpendDays: [String: [String: Int]] {
        sessionsByPreviousSpendDay ?? sessions.values.compactMap(\.lastSpendDay).reduce(into: [:]) {
            $0[$1, default: [:]]["", default: 0] += 1
        }
    }

    /// A session seen for the first time puts its whole total on the day it was created, the closest
    /// guess Devin's API allows; after that only what it adds is recorded, on the day it's noticed.
    mutating func record(_ listed: [DevinCloudSession], now: Date, calendar: Calendar, windowDays: Int) {
        let today = DailyCostReport.dayKey(now, calendar: calendar)
        let windowStartDay = DailyCostReport.windowStartDay(days: windowDays, today: now, calendar: calendar)
        var sessionSpendDays = sessionSpendDays
        for session in listed {
            guard let dollars = session.onDemandUsage else { continue }
            let spendNanos = Int((dollars * Self.nanosPerDollar).rounded())
            let mode = session.mode ?? Self.unknownMode

            // A session never seen before has, as far as the ledger knows, spent nothing yet.
            let isFirstSight = sessions[session.id] == nil
            var seen = sessions[session.id] ?? SessionSpend(spendNanos: 0, lastSeenDay: today, lastSpendDay: nil)
            let createdDay = session.createdAt.map {
                DailyCostReport.dayKey(Date(timeIntervalSince1970: TimeInterval($0)), calendar: calendar)
            }
            let day = isFirstSight ? createdDay ?? today : today

            let addedNanos = spendNanos - seen.spendNanos
            // A session created before the window may be a forgotten one, whose spend is already counted.
            if addedNanos > 0, day >= windowStartDay {
                let isFirstSpendOfTheDay = seen.lastSpendDay != day
                add(addedNanos, on: day, mode: mode, countingSession: isFirstSpendOfTheDay)
                if isFirstSpendOfTheDay {
                    sessionSpendDays[day, default: [:]][seen.lastSpendDay ?? "", default: 0] += 1
                }
                seen.lastSpendDay = day
            }
            seen.spendNanos = spendNanos
            seen.lastSeenDay = today
            sessions[session.id] = seen
        }

        sessionsByPreviousSpendDay = sessionSpendDays
        sessions = sessions.filter { $0.value.lastSeenDay >= windowStartDay }
        if lastListedAt.map({ now.timeIntervalSince($0) >= Self.listTimeGranularity }) ?? true {
            lastListedAt = now
        }
    }

    private mutating func add(_ costNanos: Int, on day: String, mode: String, countingSession: Bool) {
        let sessionCount = countingSession ? 1 : 0
        buckets[day, default: [:]][mode, default: ModelTokenTotals()] += ModelTokenTotals(
            costNanos: costNanos,
            requestCount: sessionCount,
            pricedCount: sessionCount
        )
    }
}

/// Keeps the ledger on disk, and hands its buckets to the Devin cost store's background scan.
nonisolated final class DevinCloudSpendStore: Sendable {
    static let shared = DevinCloudSpendStore(
        url: CostHistoryStore.historyURL("devin-cloud.json"), movedFrom: CostHistoryStore.cacheURL("devin-cloud.json"))

    // A working session's total moves on every poll. Devin's totals are cumulative, so whatever a
    // quit leaves unsaved is added again by the next poll.
    private static let minimumSaveInterval: TimeInterval = 60

    private struct State {
        var ledger: DevinCloudSpendLedger
        var saved: DevinCloudSpendLedger
        var savedAt: Date?
    }

    private let url: URL
    /// Where earlier versions kept the ledger.
    private let oldURL: URL?
    /// nil until first read from disk.
    private let state = OSAllocatedUnfairLock<State?>(initialState: nil)

    init(url: URL, movedFrom oldURL: URL? = nil) {
        self.url = url
        self.oldURL = oldURL
    }

    var buckets: DayModelBuckets {
        withState { $0.ledger.buckets }
    }

    var lastListedAt: Date? {
        withState { $0.ledger.lastListedAt }
    }

    func sessionCount(from firstDay: String, through lastDay: String) -> Int {
        withState { $0.ledger.sessionCount(from: firstDay, through: lastDay) }
    }

    /// Starts an empty ledger when the token belongs to someone else, so two accounts' spend never mix.
    func setOwner(_ owner: String) {
        // Asked on every poll; an unchanged owner must not reach `update`, which would write out
        // spend still waiting for its minute.
        guard withState({ $0.ledger.owner }) != owner else { return }
        update { ledger in
            ledger = DevinCloudSpendLedger()
            ledger.owner = owner
        }
    }

    /// `isCatchUp` marks a list that reached back further than usual, which is saved at once.
    func record(_ listed: [DevinCloudSession], isCatchUp: Bool, now: Date, calendar: Calendar, windowDays: Int) {
        update(savingAt: isCatchUp ? nil : now) { ledger in
            ledger.record(listed, now: now, calendar: calendar, windowDays: windowDays)
        }
    }

    /// For an account with more sessions to catch up on than can be listed: spend then builds up from now on.
    func skipCatchUp(at now: Date) {
        update { $0.lastListedAt = now }
    }

    func clear() {
        update { $0 = DevinCloudSpendLedger() }
    }

    /// Saves a change at once, or, given the time of a routine one, only when the last save is old enough.
    private func update(savingAt routineChangeTime: Date? = nil, _ change: (inout DevinCloudSpendLedger) -> Void) {
        withState { state in
            change(&state.ledger)
            let isSaveDue = routineChangeTime.map { time in
                // A clock set back would otherwise hold every save until it caught up.
                state.savedAt.map { time < $0 || time.timeIntervalSince($0) >= Self.minimumSaveInterval } ?? true
            } ?? true
            // A write that fails leaves the ledger unsaved, so the next change tries again.
            guard isSaveDue, state.ledger != state.saved, Self.save(state.ledger, to: url) else { return }
            state.saved = state.ledger
            state.savedAt = routineChangeTime ?? Date()
        }
    }

    private func withState<Result>(_ body: (inout State) -> Result) -> Result {
        state.withLock { stored in
            var current = stored ?? {
                moveFromOldURL()
                let loaded = Self.load(from: url)
                return State(ledger: loaded, saved: loaded, savedAt: nil)
            }()
            defer { stored = current }
            return body(&current)
        }
    }

    private func moveFromOldURL() {
        guard let oldURL, !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: oldURL, to: url)
    }

    private static func load(from url: URL) -> DevinCloudSpendLedger {
        CostHistoryFile.load(from: url) { $0.version == DevinCloudSpendLedger.currentVersion } ?? DevinCloudSpendLedger()
    }

    /// True when the ledger reached the file.
    private static func save(_ ledger: DevinCloudSpendLedger, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(ledger) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}
