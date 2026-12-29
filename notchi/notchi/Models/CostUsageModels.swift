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

    /// One bar of the chart: a day, or a week in a window long enough to need it.
    nonisolated struct DayEntry: Equatable, Sendable, Identifiable {
        let day: String
        let date: Date
        /// The last day counted in the bar; the same as `date` for a single day.
        let lastDate: Date
        let costUSD: Double
        let totalTokens: Int
        let requestCount: Int
        let pricedFraction: Double
        let topModel: String?
        let segments: [Segment]
        /// Distinct sessions behind a bar of several days, where a source counts them.
        var sessionCount: Int? = nil
        var sessions: Int { sessionCount ?? requestCount }
        var id: String { day }
    }

    static let shadedModelCount = 2

    let provider: CostProvider
    let entries: [DayEntry]
    let today: ModelTokenTotals
    let topModel: String?
    let shadedModels: [String]
    /// Distinct sessions behind the window's spend, where a source counts them. Adding up the days'
    /// counts would count a session once for every day it spent on.
    var windowSessionCount: Int? = nil

    var windowCostUSD: Double { entries.reduce(0) { $0 + $1.costUSD } }
    var windowTokens: Int { entries.reduce(0) { $0 + $1.totalTokens } }
    var todayCostUSD: Double { today.costUSD }
    var todayTokens: Int { today.totalTokens }
    var windowRequestCount: Int { entries.reduce(0) { $0 + $1.requestCount } }
    var todayRequestCount: Int { today.requestCount }
    /// Devin cloud spend comes per session with no token counts, and its requests are sessions.
    var countsSessions: Bool { windowTokens == 0 && windowRequestCount > 0 }
    var windowSessions: Int { windowSessionCount ?? windowRequestCount }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The first day of a window of `days` days that ends today.
    static func windowStart(days: Int, today: Date, calendar: Calendar) -> Date {
        let startOfToday = calendar.startOfDay(for: today)
        return calendar.date(byAdding: .day, value: -(days - 1), to: startOfToday) ?? startOfToday
    }

    static func windowStartDay(days: Int, today: Date, calendar: Calendar) -> String {
        dayKey(windowStart(days: days, today: today, calendar: calendar), calendar: calendar)
    }

    static func make(
        provider: CostProvider, buckets: DayModelBuckets,
        windowStart: Date, today: Date, calendar: Calendar,
        barUnit: Calendar.Component = .day,
        shadedModelCount: Int = shadedModelCount,
        sessionCount: ((_ firstDay: String, _ lastDay: String) -> Int)? = nil) -> DailyCostReport
    {
        var bars: [(key: String, date: Date, lastDate: Date, models: [String: ModelTokenTotals])] = []
        var cursor = calendar.startOfDay(for: windowStart)
        let last = calendar.startOfDay(for: today)
        let lastKey = dayKey(last, calendar: calendar)
        // After a trip west, the day it was before can still be tomorrow here. Its spend shows today until then.
        var buckets = buckets
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: last),
           let models = buckets.removeValue(forKey: dayKey(tomorrow, calendar: calendar)) {
            buckets[lastKey, default: [:]].merge(models, uniquingKeysWith: +)
        }
        var windowTotalsByModel: [String: ModelTokenTotals] = [:]
        while cursor <= last {
            let key = dayKey(cursor, calendar: calendar)
            let models = buckets[key] ?? [:]
            for (m, t) in models {
                windowTotalsByModel[m, default: ModelTokenTotals()] += t
            }
            if let bar = bars.last, let unit = calendar.dateInterval(of: barUnit, for: cursor), bar.date >= unit.start {
                bars[bars.count - 1].lastDate = cursor
                bars[bars.count - 1].models.merge(models, uniquingKeysWith: +)
            } else {
                bars.append((key, cursor, cursor, models))
            }
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor)!
        }
        let shadedModels = Array(rankedModels(in: windowTotalsByModel).prefix(shadedModelCount))
        let entries = bars.map { bar -> DayEntry in
            let totals = bar.models.values.reduce(ModelTokenTotals(), +)
            let priced = totals.requestCount == 0 ? 1 : Double(totals.pricedCount) / Double(totals.requestCount)
            return DayEntry(
                day: bar.key, date: bar.date, lastDate: bar.lastDate, costUSD: totals.costUSD,
                totalTokens: totals.totalTokens, requestCount: totals.requestCount,
                pricedFraction: priced, topModel: topModel(in: bar.models),
                segments: segments(for: bar.models, shadedModels: shadedModels),
                sessionCount: bar.date == bar.lastDate
                    ? nil : sessionCount?(bar.key, dayKey(bar.lastDate, calendar: calendar)))
        }
        let todayModels = buckets[lastKey] ?? [:]
        return DailyCostReport(
            provider: provider, entries: entries, today: todayModels.values.reduce(ModelTokenTotals(), +),
            topModel: shadedModels.first, shadedModels: shadedModels,
            windowSessionCount: bars.first.flatMap { sessionCount?($0.key, lastKey) })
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
        windowStart: Date, today: Date, calendar: Calendar,
        barUnit: Calendar.Component = .day) -> DailyCostReport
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
        let bySeries = make(
            provider: provider, buckets: seriesBuckets,
            windowStart: windowStart, today: today, calendar: calendar, barUnit: barUnit,
            shadedModelCount: series.count)
        let byModel = make(
            provider: provider, buckets: modelBuckets,
            windowStart: windowStart, today: today, calendar: calendar, barUnit: barUnit)
        let order = Dictionary(series.enumerated().map { ($0.element.key, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let entries = zip(bySeries.entries, byModel.entries).map { e, models in
            DayEntry(
                day: e.day, date: e.date, lastDate: e.lastDate, costUSD: e.costUSD,
                totalTokens: e.totalTokens, requestCount: e.requestCount,
                pricedFraction: e.pricedFraction,
                topModel: models.topModel,
                segments: e.segments.sorted { seriesOrder($0, order) < seriesOrder($1, order) })
        }
        return DailyCostReport(
            provider: provider, entries: entries, today: bySeries.today,
            topModel: byModel.topModel,
            shadedModels: bySeries.shadedModels)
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
