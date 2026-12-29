import Charts
import SwiftUI

enum CostStatFormatter {
    private static let usdFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.locale = Locale(identifier: "en_US")
        f.currencyCode = "USD"
        f.currencySymbol = "$"
        f.usesGroupingSeparator = true
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    static func tokens(_ n: Int) -> String {
        n.formatted(.number.notation(.compactName))
    }

    static func usd(_ amount: Double) -> String {
        usdFormatter.string(from: NSNumber(value: amount)) ?? String(format: "$%.2f", amount)
    }

    private static let gptPrefix = "GPT-"
    private static let longestPrefixedGptName = "GPT-5.5"

    /// Devin cloud spend is keyed by agent mode, not model; these are the modes the generic rules below misname.
    private static let devinModeNames: [String: String] = [
        DevinCloudSpendLedger.unknownMode: String(localized: "Preview"),
        "normal": "Agent",
        "fast-ultra": "Fast Ultra",
    ]

    static func modelName(_ raw: String) -> String {
        if let devinModeName = devinModeNames[raw] { return devinModeName }
        var s = raw
        if let slash = s.lastIndex(of: "/") { s = String(s[s.index(after: slash)...]) }
        if s.lowercased().hasPrefix("gpt") {
            let named = "GPT" + s.dropFirst(3)
            guard named.count > longestPrefixedGptName.count, named.hasPrefix(gptPrefix) else {
                return named
            }
            return String(named.dropFirst(gptPrefix.count))
        }
        if s.hasPrefix("claude-") { s.removeFirst("claude-".count) }
        if s.lowercased().hasPrefix("swe-") {
            return sweModelName(s.split(separator: "-").dropFirst().map(String.init))
        }
        let parts = s.split(separator: "-").map(String.init)
        guard let family = parts.first, !family.isEmpty else { return raw }
        let name = family.prefix(1).uppercased() + family.dropFirst()
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? name : "\(name) \(version)"
    }

    private static func sweModelName(_ parts: [String]) -> String {
        let version = parts.prefix { Int($0) != nil }
        guard !version.isEmpty else {
            return (["SWE"] + parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }).joined(separator: " ")
        }
        return "SWE-" + version.joined(separator: ".")
    }
}

@MainActor
struct CostDashboardView: View {
    let report: DailyCostReport?
    var sizingPeerReports: [DailyCostReport] = []
    /// When set, each bar segment is one of these series (a provider, a Claude account, …) instead of a model.
    var series: [CostSeries] = []
    var chartHeight: CGFloat = Self.defaultChartHeight
    @Binding var window: CostWindow

    @Environment(\.panelScale) private var panelScale
    @State private var selected: DailyCostReport.DayEntry?
    @State private var isHoveringWindowSwitch = false
    @State private var valueSizeCache = ValueSizeCache()

    private var scaledChartHeight: CGFloat { chartHeight * panelScale }
    private var scaledStatRowHeight: CGFloat { Self.statRowHeight * panelScale }

    private func currentEntry(_ r: DailyCostReport) -> DailyCostReport.DayEntry? {
        selected.flatMap { s in r.entries.first { $0.id == s.id } }
    }

    private static let sectionSpacing: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: Self.sectionSpacing) {
            if let report {
                statsRow(report)
                VStack(alignment: .leading, spacing: 5) {
                    chart(report)
                    if report.entries.contains(where: { $0.requestCount > 0 && $0.pricedFraction < 1 }) {
                        Text("Some models lack pricing, so cost is partial")
                            .panelFont(size: 10)
                            .foregroundStyle(.orange)
                            .padding(.bottom, -9)
                    }
                }
            } else {
                Text("Scanning usage…")
                    .panelFont(size: 13, weight: .semibold)
                    .foregroundStyle(TerminalColors.secondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: scaledStatRowHeight + Self.sectionSpacing + scaledChartHeight)
            }
        }
    }

    private static let statColumnWeights: [CGFloat] = [0.20, 0.19, 0.23, 0.19, 0.19]
    private static let windowCostColumn = 2
    private static let statSpacing: CGFloat = 12
    private static let statValueBaseSize: CGFloat = 15

    static func statItems(
        _ r: DailyCostReport,
        selected: DailyCostReport.DayEntry?,
        window: CostWindow = .month
    ) -> [(title: String, value: String)] {
        let countsSessions = r.countsSessions
        let dayCount: (title: String, value: String) = countsSessions
            ? (
                selected == nil ? String(localized: "Today's sessions") : String(localized: "Sessions"),
                CostStatFormatter.tokens(selected?.sessions ?? r.todayRequestCount)
            )
            : (
                selected.map(tokensTitle) ?? String(localized: "Today's toks"),
                CostStatFormatter.tokens(selected?.totalTokens ?? r.todayTokens)
            )
        let windowCount: (title: String, value: String) = countsSessions
            ? (window.sessionsTitle, CostStatFormatter.tokens(r.windowSessions))
            : (window.tokensTitle, CostStatFormatter.tokens(r.windowTokens))
        return [
            (
                selected.map(dateLabel) ?? String(localized: "Today"),
                CostStatFormatter.usd(selected?.costUSD ?? r.todayCostUSD)
            ),
            dayCount,
            (window.costTitle, CostStatFormatter.usd(r.windowCostUSD)),
            windowCount,
            (
                String(localized: "Top model"),
                (selected.map(\.topModel) ?? r.topModel).map(CostStatFormatter.modelName) ?? "—"
            ),
        ]
    }

    private static let modelSizingReference = "Opus 4.8"

    /// Model names are sized as the reference so a long one truncates instead of shrinking every value.
    static func sizingValueSets(_ r: DailyCostReport) -> [[String]] {
        let selections = [nil] + r.entries.filter { $0.requestCount > 0 }
        return selections.map { entry in
            var values = statItems(r, selected: entry).map(\.value)
            values[values.count - 1] = modelSizingReference
            return values
        }
    }

    @ViewBuilder private func statsRow(_ r: DailyCostReport) -> some View {
        let items = Self.statItems(r, selected: currentEntry(r), window: window)
        GeometryReader { geo in
            let available = geo.size.width - Self.statSpacing * CGFloat(items.count - 1)
            let widths = Self.statColumnWeights.map { $0 * available }
            let valueSize = valueSizeCache.size(for: [r] + sizingPeerReports, widths: widths) { reports in
                Self.fittedValueFontSize(valueSets: reports.flatMap(Self.sizingValueSets), widths: widths)
            }
            // By the bottom, so values stay level when a long title shrinks.
            HStack(alignment: .bottom, spacing: Self.statSpacing) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Group {
                        if index == Self.windowCostColumn {
                            windowSwitch(item.title, item.value, valueSize: valueSize)
                        } else {
                            stat(item.title, item.value, valueSize: valueSize)
                        }
                    }
                    .frame(width: widths[index], alignment: .leading)
                }
            }
        }
        .frame(height: scaledStatRowHeight)
    }

    private static let statRowHeight: CGFloat = 34
    // A hovered week that spans two months is a little wider than its column.
    private static let smallestTitleScale: CGFloat = 0.8

    /// The last fitted size. Every hover move redraws the row, and measuring a long window's values each time stutters.
    private final class ValueSizeCache {
        private var measured: (reports: [DailyCostReport], widths: [CGFloat], size: CGFloat)?

        func size(for reports: [DailyCostReport], widths: [CGFloat], measure: ([DailyCostReport]) -> CGFloat) -> CGFloat {
            if let measured, measured.reports == reports, measured.widths == widths { return measured.size }
            let size = measure(reports)
            measured = (reports, widths, size)
            return size
        }
    }

    private static let statLayoutSafetyMargin: CGFloat = 2

    private static func fittedValueFontSize(valueSets: [[String]], widths: [CGFloat]) -> CGFloat {
        let pairs = valueSets.flatMap { Array(zip($0, widths)) }
        var size = statValueBaseSize
        while size > 8 {
            let font = NSFont.systemFont(ofSize: size, weight: .semibold)
            let fits = pairs.allSatisfy { value, width in
                (value as NSString).size(withAttributes: [.font: font]).width <= width - statLayoutSafetyMargin
            }
            if fits { return size }
            size -= 1
        }
        return size
    }

    private func stat(_ title: String, _ value: String, valueSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).panelFont(size: 10).foregroundStyle(TerminalColors.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(Self.smallestTitleScale)
            Text(value).panelFont(size: valueSize, weight: .semibold)
                .foregroundStyle(TerminalColors.primaryText)
                .lineLimit(1)
        }
    }

    private static let windowSwitchIconSize: CGFloat = 7

    /// The window's cost doubles as its switch, as the row and the header above have no space for a picker.
    private func windowSwitch(_ title: String, _ value: String, valueSize: CGFloat) -> some View {
        Button { window = window.next } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    Text(title).panelFont(size: 10)
                    Image(systemName: "chevron.up.chevron.down")
                        .panelIcon(size: Self.windowSwitchIconSize, weight: .semibold)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(isHoveringWindowSwitch ? TerminalColors.primaryText : TerminalColors.secondaryText)
                .lineLimit(1)
                Text(value).panelFont(size: valueSize, weight: .semibold)
                    .foregroundStyle(TerminalColors.primaryText)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringWindowSwitch = $0 }
        .help(String(localized: "Change time range"))
    }

    private func shade(rank: Int, provider: CostProvider) -> Color {
        let shades = switch provider {
        case .claude: TerminalColors.claudeChartShades
        case .codex: TerminalColors.codexChartShades
        case .devin: TerminalColors.devinChartShades
        }
        return shades[min(rank, shades.count - 1)]
    }

    private static func segmentSeries(_ s: DailyCostReport.Segment, in series: [CostSeries]) -> CostSeries? {
        guard let key = s.models.first else { return nil }
        return series.first { $0.key == key }
    }

    private func segmentColor(_ s: DailyCostReport.Segment, reportProvider: CostProvider) -> Color {
        Self.segmentSeries(s, in: series)?.color ?? shade(rank: s.rank, provider: reportProvider)
    }

    nonisolated static func dayTokensTitle(dayLabel: String, bundle: Bundle = .main) -> String {
        String(
            localized: "cost.dayTokensTitle",
            defaultValue: "\(dayLabel) toks",
            bundle: bundle,
            comment: "Token column title for a hovered day. Translations may omit the date: the column beside it already shows it."
        )
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    private static let weekFormatter: DateIntervalFormatter = {
        let f = DateIntervalFormatter()
        f.dateTemplate = "MMMd"
        return f
    }()

    private static func dateLabel(_ entry: DailyCostReport.DayEntry) -> String {
        entry.date == entry.lastDate
            ? dayFormatter.string(from: entry.date)
            : weekFormatter.string(from: entry.date, to: entry.lastDate)
    }

    private static func tokensTitle(_ entry: DailyCostReport.DayEntry) -> String {
        // The column beside it already shows the week's dates, which wouldn't fit here.
        entry.date == entry.lastDate
            ? dayTokensTitle(dayLabel: dayFormatter.string(from: entry.date))
            : String(localized: "Week's toks")
    }

    private static let unselectedDayOpacity = 0.55

    private func select(_ entry: DailyCostReport.DayEntry?) {
        if let entry, entry.id != selected?.id, !entry.segments.isEmpty {
            HapticService.shared.playChartSelection()
        }
        selected = entry
    }

    /// The entry whose bar covers the date. The first bar can start before its entry, partway through a week.
    static func entry(at date: Date, in entries: [DailyCostReport.DayEntry]) -> DailyCostReport.DayEntry? {
        entries.last { $0.date <= date } ?? entries.first
    }

    private struct StackedSegment: Identifiable {
        let segment: DailyCostReport.Segment
        let yStart: Double
        let yEnd: Double
        var id: Int { segment.rank }
    }

    static let defaultChartHeight: CGFloat = 105
    private static let segmentGapPixels = 1.0
    private static let hoverGracePixels: CGFloat = 12
    private static let halfDay: TimeInterval = 43_200
    private static func xDomain(_ r: DailyCostReport, barUnit: Calendar.Component) -> ClosedRange<Date> {
        let calendar = Calendar.current
        let start = r.entries.first?.date ?? calendar.startOfDay(for: Date())
        let lastDay = r.entries.last?.date ?? start
        let firstBar = calendar.dateInterval(of: barUnit, for: start)
        let lastBar = calendar.dateInterval(of: barUnit, for: lastDay)
        return (firstBar?.start ?? start) ... (lastBar?.end ?? lastDay)
    }

    private static func stackedSegments(
        _ e: DailyCostReport.DayEntry, gap: Double) -> [StackedSegment]
    {
        var result: [StackedSegment] = []
        var cumulative = 0.0
        for s in e.segments {
            let inset = result.isEmpty ? 0 : min(gap, s.costUSD / 2)
            result.append(StackedSegment(
                segment: s, yStart: cumulative + inset, yEnd: cumulative + s.costUSD))
            cumulative += s.costUSD
        }
        return result
    }

    private static let tooltipRowHeight: CGFloat = 12
    private static let tooltipRowSpacing: CGFloat = 3
    private static let tooltipVerticalPadding: CGFloat = 5

    /// As many as fit the default chart height.
    private static let maxTooltipRows = 6

    /// Names every model of the day. Past the limit, the cheapest models sharing the last color share an
    /// "Other" row; a model with its own color keeps its row, so rows match the bar.
    static func tooltipRows(
        _ e: DailyCostReport.DayEntry, series: [CostSeries]
    ) -> [(segment: DailyCostReport.Segment, label: String)] {
        e.segments.flatMap { s -> [(segment: DailyCostReport.Segment, label: String)] in
            if let series = segmentSeries(s, in: series) {
                return [(s, tooltipLabel(series.name, s.costUSD))]
            }
            let availableRows = max(maxTooltipRows - (e.segments.count - 1), 1)
            let namedCount = s.modelCosts.count <= availableRows ? s.modelCosts.count : availableRows - 1
            var labels = s.modelCosts.prefix(namedCount).map {
                tooltipLabel(CostStatFormatter.modelName($0.model), $0.costUSD)
            }
            let unnamed = s.modelCosts.dropFirst(namedCount)
            if !unnamed.isEmpty {
                labels.append(tooltipLabel(String(localized: "Other"), unnamed.reduce(0) { $0 + $1.costUSD }))
            }
            return labels.map { (s, $0) }
        }
    }

    private static func tooltipLabel(_ name: String, _ costUSD: Double) -> String {
        "\(name) \(CostStatFormatter.usd(costUSD))"
    }

    private func tooltip(_ rows: [(color: Color, label: String)]) -> some View {
        VStack(alignment: .leading, spacing: Self.tooltipRowSpacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    Circle().fill(row.color).frame(width: 6, height: 6)
                    Text(row.label)
                        .panelFont(size: 10)
                        .foregroundStyle(TerminalColors.primaryText)
                        .lineLimit(1)
                }
                .frame(height: Self.tooltipRowHeight)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, Self.tooltipVerticalPadding)
        .hoverBubble()
    }

    @ViewBuilder private func chart(_ r: DailyCostReport) -> some View {
        let gap = (r.entries.map(\.costUSD).max() ?? 0) * Self.segmentGapPixels / scaledChartHeight
        Chart(r.entries) { e in
            ForEach(Self.stackedSegments(e, gap: gap)) { s in
                BarMark(
                    x: .value("Day", e.date, unit: window.barUnit),
                    yStart: .value("Cost", s.yStart),
                    yEnd: .value("Cost", s.yEnd))
                    .foregroundStyle(segmentColor(s.segment, reportProvider: r.provider))
                    .opacity(selected == nil || selected?.id == e.id ? 1 : Self.unselectedDayOpacity)
            }
        }
        .chartXScale(domain: Self.xDomain(r, barUnit: window.barUnit))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .animation(.easeOut(duration: 0.15), value: selected)
        .frame(height: scaledChartHeight)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotFrame = proxy.plotFrame else { return }
                            let origin = geo[plotFrame].origin
                            let x = location.x - origin.x
                            let y = location.y - origin.y
                            guard let date: Date = proxy.value(atX: x),
                                  let entry = Self.entry(at: date, in: r.entries),
                                  let barTop = proxy.position(forY: entry.costUSD)
                            else {
                                select(nil)
                                return
                            }
                            select(y >= barTop - Self.hoverGracePixels ? entry : nil)
                        case .ended:
                            select(nil)
                        }
                    }
                if let selected = currentEntry(r), let plotFrame = proxy.plotFrame {
                    let rows = Self.tooltipRows(selected, series: series)
                        .map { (color: segmentColor($0.segment, reportProvider: r.provider), label: $0.label) }
                    if !rows.isEmpty,
                       let barX = proxy.position(forX: selected.date.addingTimeInterval(Self.halfDay))
                    {
                        let onLeftHalf = barX < geo[plotFrame].width / 2
                        tooltip(rows)
                            .padding(2)
                            .frame(
                                maxWidth: .infinity, maxHeight: .infinity,
                                alignment: onLeftHalf ? .topTrailing : .topLeading)
                    }
                }
            }
        }
    }
}

/// A stack in a combined cost chart, keyed like the segments `DailyCostReport.combined` makes.
struct CostSeries: Equatable {
    let key: String
    let name: String
    let color: Color

    static let providers: [CostSeries] = [
        CostSeries(key: CostProvider.claude.rawValue, name: AgentProvider.claude.displayName, color: TerminalColors.claudeOrangeDeep),
        CostSeries(key: CostProvider.codex.rawValue, name: AgentProvider.codex.displayName, color: TerminalColors.codexAccent),
        CostSeries(key: CostProvider.devin.rawValue, name: AgentProvider.devin.displayName, color: TerminalColors.devinAccent),
    ]
}
