import Foundation

nonisolated enum CostProvider: String, Codable, Sendable, CaseIterable {
    case claude
    case codex
    case devin
}

nonisolated struct ModelTokenTotals: Equatable, Sendable, Codable {
    var input: Int = 0
    var cacheRead: Int = 0
    var cacheCreation: Int = 0
    var cacheCreation1h: Int = 0
    var output: Int = 0
    var costNanos: Int = 0
    var requestCount: Int = 0
    var pricedCount: Int = 0

    var totalTokens: Int { input + cacheRead + cacheCreation + output }
    var costUSD: Double { Double(costNanos) / 1_000_000_000 }

    static func + (l: ModelTokenTotals, r: ModelTokenTotals) -> ModelTokenTotals {
        ModelTokenTotals(
            input: l.input + r.input, cacheRead: l.cacheRead + r.cacheRead,
            cacheCreation: l.cacheCreation + r.cacheCreation,
            cacheCreation1h: l.cacheCreation1h + r.cacheCreation1h,
            output: l.output + r.output, costNanos: l.costNanos + r.costNanos,
            requestCount: l.requestCount + r.requestCount, pricedCount: l.pricedCount + r.pricedCount)
    }

    static func += (l: inout ModelTokenTotals, r: ModelTokenTotals) {
        l = l + r
    }
}

typealias DayModelBuckets = [String: [String: ModelTokenTotals]]

nonisolated struct DailyCostReport: Equatable, Sendable {
    nonisolated struct ModelCost: Equatable, Sendable {
        let model: String
        let costUSD: Double
    }

    nonisolated struct Segment: Equatable, Sendable, Identifiable {
        let rank: Int
        /// Most expensive first.
        let modelCosts: [ModelCost]
        var models: [String] { modelCosts.map(\.model) }
        var costUSD: Double { modelCosts.reduce(0) { $0 + $1.costUSD } }
        var id: Int { rank }
    }

    nonisolated struct DayEntry: Equatable, Sendable, Identifiable {
        let day: String
        let date: Date
        let costUSD: Double
        let totalTokens: Int
        let requestCount: Int
        let pricedFraction: Double
        let topModel: String?
        let segments: [Segment]
        var id: String { day }
    }

    static let shadedModelCount = 2

    let provider: CostProvider
    let entries: [DayEntry]
    let topModel: String?
    let shadedModels: [String]
    /// Distinct sessions behind the window's spend, where a source counts them. Adding up the days'
    /// counts would count a session once for every day it spent on.
    var windowSessionCount: Int? = nil

    var windowCostUSD: Double { entries.reduce(0) { $0 + $1.costUSD } }
    var windowTokens: Int { entries.reduce(0) { $0 + $1.totalTokens } }
    var todayCostUSD: Double { entries.last?.costUSD ?? 0 }
    var todayTokens: Int { entries.last?.totalTokens ?? 0 }
    var windowRequestCount: Int { entries.reduce(0) { $0 + $1.requestCount } }
    var todayRequestCount: Int { entries.last?.requestCount ?? 0 }
    /// Devin cloud spend comes per session with no token counts, and its requests are sessions.
    var countsSessions: Bool { windowTokens == 0 && windowRequestCount > 0 }
    var windowSessions: Int { windowSessionCount ?? windowRequestCount }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func make(
        provider: CostProvider, buckets: DayModelBuckets,
        windowStart: Date, today: Date, calendar: Calendar,
        shadedModelCount: Int = shadedModelCount) -> DailyCostReport
    {
        var days: [(key: String, date: Date, models: [String: ModelTokenTotals])] = []
        var cursor = calendar.startOfDay(for: windowStart)
        let last = calendar.startOfDay(for: today)
        var windowTotalsByModel: [String: ModelTokenTotals] = [:]
        while cursor <= last {
            let key = dayKey(cursor, calendar: calendar)
            let models = buckets[key] ?? [:]
            for (m, t) in models {
                windowTotalsByModel[m, default: ModelTokenTotals()] += t
            }
            days.append((key, cursor, models))
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        let shadedModels = Array(rankedModels(in: windowTotalsByModel).prefix(shadedModelCount))
        let entries = days.map { day -> DayEntry in
            var totals = ModelTokenTotals()
            for t in day.models.values { totals += t }
            let priced = totals.requestCount == 0 ? 1 : Double(totals.pricedCount) / Double(totals.requestCount)
            return DayEntry(
                day: day.key, date: day.date, costUSD: totals.costUSD,
                totalTokens: totals.totalTokens, requestCount: totals.requestCount,
                pricedFraction: priced, topModel: topModel(in: day.models),
                segments: segments(for: day.models, shadedModels: shadedModels))
        }
        return DailyCostReport(
            provider: provider, entries: entries,
            topModel: shadedModels.first, shadedModels: shadedModels)
    }

    static func segments(
        for models: [String: ModelTokenTotals], shadedModels: [String]) -> [Segment]
    {
        var result: [Segment] = []
        for (rank, model) in shadedModels.enumerated() {
            if let cost = models[model]?.costUSD, cost > 0 {
                result.append(Segment(rank: rank, modelCosts: [ModelCost(model: model, costUSD: cost)]))
            }
        }
        let others = models.filter { !shadedModels.contains($0.key) && $0.value.costUSD > 0 }
        if !others.isEmpty {
            let modelCosts = others
                .sorted { lhs, rhs in
                    lhs.value.costUSD != rhs.value.costUSD
                        ? lhs.value.costUSD > rhs.value.costUSD
                        : lhs.key < rhs.key
                }
                .map { ModelCost(model: $0.key, costUSD: $0.value.costUSD) }
            result.append(Segment(rank: shadedModels.count, modelCosts: modelCosts))
        }
        return result
    }

    static func combinedAcrossProviders(
        _ perProvider: [(provider: CostProvider, buckets: DayModelBuckets)],
        windowStart: Date, today: Date, calendar: Calendar) -> DailyCostReport
    {
        combined(
            CostProvider.allCases.compactMap { provider in
                perProvider.first { $0.provider == provider }.map { (provider.rawValue, $0.buckets) }
            },
            provider: perProvider.first?.provider ?? .claude,
            windowStart: windowStart, today: today, calendar: calendar)
    }

    /// One bar segment per series (a provider, a Claude account, …), stacked in the given order;
    /// each segment's `models` holds just its series key.
    static func combined(
        _ series: [(key: String, buckets: DayModelBuckets)], provider: CostProvider,
        windowStart: Date, today: Date, calendar: Calendar) -> DailyCostReport
    {
        var seriesBuckets: DayModelBuckets = [:]
        var modelBuckets: DayModelBuckets = [:]
        for (key, buckets) in series {
            for (day, models) in buckets {
                for (model, totals) in models {
                    seriesBuckets[day, default: [:]][key, default: ModelTokenTotals()] += totals
                    modelBuckets[day, default: [:]][model, default: ModelTokenTotals()] += totals
                }
            }
        }
        let base = make(
            provider: provider, buckets: seriesBuckets,
            windowStart: windowStart, today: today, calendar: calendar,
            shadedModelCount: series.count)
        let order = Dictionary(series.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var windowTotalsByModel: [String: ModelTokenTotals] = [:]
        for entry in base.entries {
            for (model, totals) in modelBuckets[entry.day] ?? [:] {
                windowTotalsByModel[model, default: ModelTokenTotals()] += totals
            }
        }
        let entries = base.entries.map { e in
            DayEntry(
                day: e.day, date: e.date, costUSD: e.costUSD,
                totalTokens: e.totalTokens, requestCount: e.requestCount,
                pricedFraction: e.pricedFraction,
                topModel: topModel(in: modelBuckets[e.day] ?? [:]),
                segments: e.segments.sorted { seriesOrder($0, order) < seriesOrder($1, order) })
        }
        return DailyCostReport(
            provider: base.provider, entries: entries,
            topModel: topModel(in: windowTotalsByModel),
            shadedModels: base.shadedModels)
    }

    private static func seriesOrder(_ segment: Segment, _ order: [String: Int]) -> Int {
        segment.models.first.flatMap { order[$0] } ?? order.count
    }

    /// Adds up several sources' buckets, e.g. every Claude account's.
    static func merged(_ sources: [DayModelBuckets]) -> DayModelBuckets {
        var result: DayModelBuckets = [:]
        for buckets in sources {
            for (day, models) in buckets {
                for (model, totals) in models {
                    result[day, default: [:]][model, default: ModelTokenTotals()] += totals
                }
            }
        }
        return result
    }

    static func rankedModels(in totalsByModel: [String: ModelTokenTotals]) -> [String] {
        totalsByModel
            .sorted { lhs, rhs in
                if lhs.value.costNanos != rhs.value.costNanos {
                    return lhs.value.costNanos > rhs.value.costNanos
                }
                if lhs.value.totalTokens != rhs.value.totalTokens {
                    return lhs.value.totalTokens > rhs.value.totalTokens
                }
                return lhs.key < rhs.key
            }
            .map(\.key)
    }

    static func topModel(in totalsByModel: [String: ModelTokenTotals]) -> String? {
        rankedModels(in: totalsByModel).first
    }
}
