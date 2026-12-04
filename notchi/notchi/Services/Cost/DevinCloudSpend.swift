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
    /// Stands in for the mode of a session Devin gives none.
    static let unknownMode = "devin"
    private static let nanosPerDollar = 1_000_000_000.0

    var version = Self.currentVersion
    var sessions: [String: SessionSpend] = [:]
    /// Spend by day and Devin mode. `requestCount` counts sessions; there are no token counts.
    var buckets: DayModelBuckets = [:]
    /// false until a whole window of sessions has been read once; later polls list only the last day's.
    var isBackfilled = false

    /// A session seen for the first time puts its whole total on the day it was created, the closest
    /// guess Devin's API allows; after that only what it adds is recorded, on the day it's noticed.
    mutating func record(_ listed: [DevinCloudSession], now: Date, calendar: Calendar, windowDays: Int) {
        let today = DailyCostReport.dayKey(now, calendar: calendar)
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
            if addedNanos > 0 {
                add(addedNanos, on: day, mode: mode, countingSession: seen.lastSpendDay != day)
                seen.lastSpendDay = day
            }
            seen.spendNanos = spendNanos
            seen.lastSeenDay = today
            sessions[session.id] = seen
        }

        let windowStart = calendar.date(byAdding: .day, value: -(windowDays - 1), to: calendar.startOfDay(for: now)) ?? now
        let windowStartDay = DailyCostReport.dayKey(windowStart, calendar: calendar)
        buckets = buckets.filter { $0.key >= windowStartDay }
        sessions = sessions.filter { $0.value.lastSeenDay >= windowStartDay }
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
    static let shared = DevinCloudSpendStore(url: CostHistoryStore.cacheURL("devin-cloud.json"))

    // A working session's total moves on every poll. Devin's totals are cumulative, so whatever a
    // quit leaves unsaved is added again by the next poll.
    private static let minimumSaveInterval: TimeInterval = 60

    private struct State {
        var ledger: DevinCloudSpendLedger
        var saved: DevinCloudSpendLedger
        var savedAt: Date?
    }

    private let url: URL
    /// nil until first read from disk.
    private let state = OSAllocatedUnfairLock<State?>(initialState: nil)

    init(url: URL) {
        self.url = url
    }

    var buckets: DayModelBuckets {
        withState { $0.ledger.buckets }
    }

    var isBackfilled: Bool {
        withState { $0.ledger.isBackfilled }
    }

    func record(_ listed: [DevinCloudSession], coversWholeWindow: Bool, now: Date, calendar: Calendar, windowDays: Int) {
        // The month read once after connecting is saved at once; it isn't read again.
        update(savingAt: coversWholeWindow ? nil : now) { ledger in
            ledger.record(listed, now: now, calendar: calendar, windowDays: windowDays)
            ledger.isBackfilled = ledger.isBackfilled || coversWholeWindow
        }
    }

    /// For an account with more sessions in a window than can be listed: spend then builds up from now on.
    func skipBackfill() {
        update { $0.isBackfilled = true }
    }

    func clear() {
        update { $0 = DevinCloudSpendLedger() }
    }

    /// Saves a change at once, or, given the time of a routine one, only when the last save is old enough.
    private func update(savingAt routineChangeTime: Date? = nil, _ change: (inout DevinCloudSpendLedger) -> Void) {
        withState { state in
            change(&state.ledger)
            let isSaveDue = routineChangeTime.map { time in
                state.savedAt.map { time.timeIntervalSince($0) >= Self.minimumSaveInterval } ?? true
            } ?? true
            guard isSaveDue, state.ledger != state.saved else { return }
            Self.save(state.ledger, to: url)
            state.saved = state.ledger
            state.savedAt = routineChangeTime ?? Date()
        }
    }

    private func withState<Result>(_ body: (inout State) -> Result) -> Result {
        state.withLock { stored in
            var current = stored ?? {
                let loaded = Self.load(from: url)
                return State(ledger: loaded, saved: loaded, savedAt: nil)
            }()
            defer { stored = current }
            return body(&current)
        }
    }

    private static func load(from url: URL) -> DevinCloudSpendLedger {
        guard let data = try? Data(contentsOf: url),
              let ledger = try? JSONDecoder().decode(DevinCloudSpendLedger.self, from: data),
              ledger.version == DevinCloudSpendLedger.currentVersion else {
            return DevinCloudSpendLedger()
        }
        return ledger
    }

    private static func save(_ ledger: DevinCloudSpendLedger, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(ledger).write(to: url, options: .atomic)
    }
}
