import SwiftUI

struct UsageDetailView: View {
    let claudeUsage: ClaudeUsageService
    let codexUsage: CodexUsageService
    let devinUsage: DevinUsageService
    let costStore: CostHistoryStore
    let codexCostStore: CostHistoryStore
    let devinCostStore: CostHistoryStore
    let defaultProvider: AgentProvider
    let outages: [AgentProvider: ProviderOutage]
    /// Every Claude account running notchi, and those only another Mac uses; with two or more, the Claude tab can
    /// switch between them.
    let claudeAccounts: [ClaudeAccountUsage]
    let otherMac: OtherMac?

    struct ClaudeAccountUsage: Identifiable {
        let id: String
        let name: String
        let color: Color
        /// Nil for an account only another Mac uses.
        let usage: ClaudeUsageService?
        /// Nil until the account's cost history has been set up.
        let cost: CostHistoryStore?
        /// Nil for an account only this Mac uses.
        let otherMacShare: OtherMacShare?

        init(
            id: String,
            name: String,
            color: Color,
            usage: ClaudeUsageService?,
            cost: CostHistoryStore? = nil,
            otherMacShare: OtherMacShare? = nil
        ) {
            self.id = id
            self.name = name
            self.color = color
            self.usage = usage
            self.cost = cost
            self.otherMacShare = otherMacShare
        }
    }

    /// The Mac whose agents are included, through T3 Code.
    struct OtherMac {
        let name: String
        /// Nil when Codex isn't used there.
        var codexShare: OtherMacShare?
    }

    /// What another Mac's agents add to the numbers of an account or provider.
    struct OtherMacShare {
        /// The limits as last read there.
        let periods: [UsagePeriodDisplay]
        /// What it takes to have their costs counted too, if they aren't.
        var spendRequirement: T3RemoteUsage.SpendRequirement?
    }

    /// Picks every Claude account at once: one chart stacked by account, without usage rows.
    static let allClaudeAccountsId = "notchi.allClaudeAccounts"

    enum UsageTab: Hashable {
        case provider(AgentProvider)
        case all
    }

    @State private var selectedTab: UsageTab
    @State private var selectedClaudeAccountId: String?
    @State private var isClaudeAccountsExpanded = false
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @AppStorage(AppSettings.costWindowKey) private var costWindow = CostWindow.month
    @Environment(\.panelScale) private var panelScale

    init(
        claudeUsage: ClaudeUsageService,
        codexUsage: CodexUsageService,
        devinUsage: DevinUsageService,
        costStore: CostHistoryStore,
        codexCostStore: CostHistoryStore,
        devinCostStore: CostHistoryStore,
        defaultProvider: AgentProvider,
        outages: [AgentProvider: ProviderOutage] = ProviderStatusService.shared.outages,
        claudeAccounts: [ClaudeAccountUsage] = [],
        initialClaudeAccountId: String? = nil,
        otherMac: OtherMac? = nil
    ) {
        self.claudeUsage = claudeUsage
        self.codexUsage = codexUsage
        self.devinUsage = devinUsage
        self.costStore = costStore
        self.codexCostStore = codexCostStore
        self.devinCostStore = devinCostStore
        self.defaultProvider = defaultProvider
        self.outages = outages
        self.claudeAccounts = claudeAccounts
        self.otherMac = otherMac
        _selectedClaudeAccountId = State(initialValue: initialClaudeAccountId)
        _selectedTab = State(initialValue: .provider(defaultProvider))
    }

    var claudeHasData: Bool {
        claudeUsage.hasUsageData || claudeCostStores.contains(where: hasSpend) || claudeAccounts.contains(where: hasData)
    }

    /// Whether the store has anything to show in the chosen window. Its older history alone would keep
    /// tabs around for providers that are no longer used.
    private func hasSpend(_ store: CostHistoryStore) -> Bool {
        store.report(over: costWindow).map { $0.windowRequestCount > 0 } ?? false
    }

    var showsClaudeAccountPicker: Bool {
        claudeAccounts.count > 1
    }

    var isShowingAllClaudeAccounts: Bool {
        showsClaudeAccountPicker && selectedClaudeAccountId == Self.allClaudeAccountsId
    }

    /// The Claude spend that counts: every account's running notchi, else the default one's.
    private var claudeCostStores: [CostHistoryStore] {
        claudeAccounts.isEmpty ? [costStore] : claudeAccounts.compactMap(\.cost)
    }

    private func combinedCostReport(_ series: [(key: String, buckets: DayModelBuckets)]) -> DailyCostReport {
        let today = Date()
        let calendar = costStore.calendar
        return DailyCostReport.combined(
            series, provider: .claude, windowStart: costWindow.start(today: today, calendar: calendar),
            today: today, calendar: calendar, barUnit: costWindow.barUnit)
    }

    /// Every Claude account's spend, one stack per account; nil while no account has a cost history.
    var claudeAccountsCostReport: DailyCostReport? {
        let series = claudeAccounts.compactMap { account in account.cost.map { (key: account.id, buckets: $0.buckets) } }
        return series.isEmpty ? nil : combinedCostReport(series)
    }

    /// The accounts the All tab lists under Claude when expanded, in account order.
    var claudeAccountsWithSpend: [ClaudeAccountUsage] {
        claudeAccounts.filter { $0.cost.map(hasSpend) ?? false }
    }

    /// A single account's row would only repeat the Claude total.
    var canExpandClaudeAccounts: Bool {
        claudeAccountsWithSpend.count > 1
    }

    private var claudeAccountSeries: [CostSeries] {
        claudeAccounts.map { CostSeries(key: $0.id, name: $0.name, color: $0.color) }
    }

    /// The Claude tab's chart: the picked account's spend, or every account's under All.
    var claudeCostReport: DailyCostReport? {
        if isShowingAllClaudeAccounts { return claudeAccountsCostReport }
        guard let selectedClaudeAccount else { return costStore.report(over: costWindow) }
        return selectedClaudeAccount.cost?.report(over: costWindow)
    }

    /// All Claude spend, for the tab comparing providers.
    private var claudeTotalCostReport: DailyCostReport? {
        claudeAccountsCostReport ?? claudeCostStores.first?.report(over: costWindow)
    }

    private var claudeCostBuckets: DayModelBuckets {
        let stores = claudeCostStores
        return stores.count == 1 ? stores[0].buckets : DailyCostReport.merged(stores.map(\.buckets))
    }

    /// The picked account, else the first one with something to show, which the picker then shows as picked.
    private var selectedClaudeAccount: ClaudeAccountUsage? {
        claudeAccounts.first { $0.id == selectedClaudeAccountId } ?? claudeAccounts.first(where: hasData) ?? claudeAccounts.first
    }

    private func hasData(_ account: ClaudeAccountUsage) -> Bool {
        account.usage?.hasUsageData == true || account.otherMacShare?.periods.isEmpty == false || account.cost.map(hasSpend) == true
    }

    /// The Claude usage the tab shows: the picked account's, else the one this view was given.
    private var selectedClaudeUsage: ClaudeUsageService? {
        guard let selectedClaudeAccount else { return claudeUsage }
        return selectedClaudeAccount.usage
    }

    /// Another Mac's reading of the shown limits, when this Mac has none or only old ones.
    private var otherMacPeriods: [UsagePeriodDisplay]? {
        let (own, other) = switch resolvedProvider {
        case .claude: (selectedClaudeUsage.map(Self.claudePeriods) ?? [], selectedClaudeAccount?.otherMacShare?.periods ?? [])
        case .codex: (codexPeriods, otherMac?.codexShare?.periods ?? [])
        case .devin: ([UsagePeriodDisplay](), [UsagePeriodDisplay]())
        }
        let isNewer = own.isEmpty || own.contains(where: \.isStale) && !other.contains(where: \.isStale)
        return isNewer && !other.isEmpty ? other : nil
    }

    static func claudePeriods(_ usage: ClaudeUsageService) -> [UsagePeriodDisplay] {
        let stale = usage.isUsageStale
        let heldOver = usage.isWeeklyUsageHeldOver
        return [
            UsageMetrics.periodDisplay(title: String(localized: "Session"), usage: usage.currentUsage, isStale: stale),
            UsageMetrics.periodDisplay(title: String(localized: "Weekly"), usage: usage.currentWeeklyUsage, isStale: heldOver),
            UsageMetrics.periodDisplay(
                title: usage.currentModelUsageName ?? String(localized: "Model"),
                usage: usage.currentModelUsage,
                isStale: heldOver
            ),
        ].compactMap { $0 }
    }

    var codexHasData: Bool {
        codexUsage.hasUsageData || otherMac?.codexShare?.periods.isEmpty == false || hasSpend(codexCostStore)
    }

    var devinHasData: Bool {
        devinUsage.hasUsageData || hasSpend(devinCostStore)
    }

    private var costsByProvider: [(provider: AgentProvider, report: DailyCostReport?)] {
        [
            (.claude, claudeTotalCostReport),
            (.codex, codexCostStore.report(over: costWindow)),
            (.devin, devinCostStore.report(over: costWindow)),
        ]
    }

    private var providersWithSpend: [AgentProvider] {
        Self.providersWithData(
            claudeHasData: claudeCostStores.contains(where: hasSpend),
            codexHasData: hasSpend(codexCostStore),
            devinHasData: hasSpend(devinCostStore)
        )
    }

    private var providersWithData: [AgentProvider] {
        Self.providersWithData(claudeHasData: claudeHasData, codexHasData: codexHasData, devinHasData: devinHasData)
    }

    var showsToggle: Bool {
        providersWithData.count > 1
    }

    private var showsAllTab: Bool {
        providersWithSpend.count > 1
    }

    var tabs: [UsageTab] {
        providersWithData.map(UsageTab.provider) + (showsAllTab ? [.all] : [])
    }

    private var resolvedTab: UsageTab {
        switch selectedTab {
        case .all where showsAllTab:
            return .all
        case .all:
            return .provider(Self.resolvedProvider(
                selected: defaultProvider,
                claudeHasData: claudeHasData,
                codexHasData: codexHasData,
                devinHasData: devinHasData
            ))
        case .provider(let provider):
            return .provider(Self.resolvedProvider(
                selected: provider,
                claudeHasData: claudeHasData,
                codexHasData: codexHasData,
                devinHasData: devinHasData
            ))
        }
    }

    private var resolvedProvider: AgentProvider {
        switch resolvedTab {
        case .provider(let provider): provider
        case .all: defaultProvider
        }
    }

    static func resolvedProvider(
        selected: AgentProvider,
        claudeHasData: Bool,
        codexHasData: Bool,
        devinHasData: Bool = false
    ) -> AgentProvider {
        let withData = providersWithData(claudeHasData: claudeHasData, codexHasData: codexHasData, devinHasData: devinHasData)
        guard let firstWithData = withData.first, !withData.contains(selected) else {
            return selected
        }
        return firstWithData
    }

    private static func providersWithData(claudeHasData: Bool, codexHasData: Bool, devinHasData: Bool) -> [AgentProvider] {
        [(AgentProvider.claude, claudeHasData), (.codex, codexHasData), (.devin, devinHasData)]
            .filter(\.1)
            .map(\.0)
    }

    private var codexPeriods: [UsagePeriodDisplay] {
        let stale = codexUsage.isUsageStale
        return [
            UsageMetrics.periodDisplay(title: String(localized: "Session"), usage: codexUsage.currentUsage, isStale: stale),
            UsageMetrics.periodDisplay(title: String(localized: "Weekly"), usage: codexUsage.currentWeeklyUsage, isStale: stale),
            UsageMetrics.periodDisplay(title: String(localized: "Reviews"), usage: codexUsage.currentReviewsUsage, isStale: stale),
        ].compactMap { $0 }
    }

    var periods: [UsagePeriodDisplay] {
        if let otherMacPeriods { return otherMacPeriods }
        switch resolvedProvider {
        case .claude:
            return selectedClaudeUsage.map(Self.claudePeriods) ?? []
        case .codex:
            return codexPeriods
        case .devin:
            return [
                UsageMetrics.periodDisplay(title: String(localized: "Daily"), usage: devinUsage.currentUsage, isStale: devinUsage.isUsageStale),
                UsageMetrics.periodDisplay(title: String(localized: "Weekly"), usage: devinUsage.currentWeeklyUsage, isStale: devinUsage.isUsageStale),
            ].compactMap { $0 }
        }
    }

    private var codexCreditsUSD: Double? {
        resolvedProvider == .codex && !codexUsage.hasUnlimitedCredits ? codexUsage.currentExtraCreditsUSD : nil
    }

    private var extraUsage: ExtraUsageDisplay? {
        // Another Mac's limits come with their own.
        resolvedProvider == .claude && otherMacPeriods == nil
            ? UsageMetrics.extraUsageDisplay(selectedClaudeUsage?.currentExtraUsage)
            : nil
    }

    private var combinedReport: DailyCostReport? {
        showsAllTab ? allTabCostReport(splittingClaudeAccounts: false) : nil
    }

    private var isSplittingClaudeAccounts: Bool {
        isClaudeAccountsExpanded && canExpandClaudeAccounts
    }

    /// The All tab's chart: one stack per provider, with Claude's split by account when asked.
    func allTabCostReport(splittingClaudeAccounts: Bool) -> DailyCostReport? {
        let otherProviders: [(key: String, buckets: DayModelBuckets)] = [
            (CostProvider.codex.rawValue, codexCostStore.buckets),
            (CostProvider.devin.rawValue, devinCostStore.buckets),
        ]
        let claude: [(key: String, buckets: DayModelBuckets)] = splittingClaudeAccounts
            ? claudeAccountsWithSpend.compactMap { account in account.cost.map { (account.id, $0.buckets) } }
            : [(CostProvider.claude.rawValue, claudeCostBuckets)]
        return combinedCostReport(claude + otherProviders)
    }

    private var allTabSeries: [CostSeries] {
        guard isSplittingClaudeAccounts else { return CostSeries.providers }
        let accounts = claudeAccountsWithSpend.map { CostSeries(key: $0.id, name: $0.name, color: $0.color) }
        return accounts + CostSeries.providers.filter { $0.key != CostProvider.claude.rawValue }
    }

    static func chartHeight(showGrassIsland: Bool) -> CGFloat {
        showGrassIsland ? CostDashboardView.defaultChartHeight : 150
    }

    static func sectionSpacing(showGrassIsland: Bool) -> CGFloat {
        showGrassIsland ? 10 : 15
    }

    @ViewBuilder private var costDashboard: some View {
        let chartHeight = Self.chartHeight(showGrassIsland: showGrassIsland)
        switch resolvedTab {
        case .provider(let provider):
            CostDashboardView(
                report: costReport(for: provider),
                sizingPeerReports: (costsByProvider.filter { $0.provider != provider }.map(\.report)
                    + [combinedReport]).compactMap { $0 },
                series: provider == .claude && isShowingAllClaudeAccounts ? claudeAccountSeries : [],
                chartHeight: chartHeight,
                window: $costWindow)
        case .all:
            CostDashboardView(
                report: showsAllTab ? allTabCostReport(splittingClaudeAccounts: isSplittingClaudeAccounts) : nil,
                sizingPeerReports: costsByProvider.compactMap(\.report),
                series: allTabSeries,
                chartHeight: chartHeight,
                window: $costWindow)
        }
    }

    static func usesTwoColumnLayout(rowCount: Int, showGrassIsland: Bool) -> Bool {
        rowCount >= 3 && showGrassIsland
    }

    var showsUnlimitedCredits: Bool {
        resolvedProvider == .codex && codexUsage.hasUnlimitedCredits
    }

    var showsStaleUnlimitedCredits: Bool {
        showsUnlimitedCredits && codexUsage.isUsageStale
    }

    var showsDevinNoQuotaPlan: Bool {
        resolvedProvider == .devin && devinUsage.hasNoQuota
    }

    private var usageRowCount: Int {
        periods.count + (extraUsage == nil ? 0 : 1) + (codexCreditsUSD == nil ? 0 : 1)
            + (showsUnlimitedCredits ? 1 : 0) + (showsDevinNoQuotaPlan ? 1 : 0)
    }

    @ViewBuilder private var usageRows: some View {
        ForEach(periods, id: \.title) { period in
            UsagePeriodRowView(display: period)
        }

        if let extraUsage {
            ExtraUsageRowView(display: extraUsage)
        }

        if showsUnlimitedCredits {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("No spending cap")
                    .panelFont(size: 14, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                if showsStaleUnlimitedCredits {
                    Text("stale data")
                        .panelFont(size: 10)
                        .foregroundColor(TerminalColors.secondaryText)
                }
            }
        }

        if let codexCreditsUSD {
            CodexCreditsRowView(remainingUSD: codexCreditsUSD)
        }

        if showsDevinNoQuotaPlan {
            DevinNoQuotaPlanRowView(planName: devinUsage.planName, isStale: devinUsage.isUsageStale)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.sectionSpacing(showGrassIsland: showGrassIsland)) {
            header
                .padding(.bottom, -4)
                // The other Mac's name shows over the numbers below.
                .zIndex(1)

            costDashboard
                .padding(.bottom, showGrassIsland ? -4 : 2)

            switch resolvedTab {
            case .provider(.claude) where isShowingAllClaudeAccounts:
                claudeAccountBreakdown
            case .provider:
                usageGrid(rowCount: usageRowCount) { usageRows }
            case .all:
                providerBreakdown
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func usageGrid<Rows: View>(rowCount: Int, @ViewBuilder rows: () -> Rows) -> some View {
        if Self.usesTwoColumnLayout(rowCount: rowCount, showGrassIsland: showGrassIsland) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 14, alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading),
                ],
                spacing: 12
            ) {
                rows()
            }
        } else {
            rows()
        }
    }

    private static let accountDotSize: CGFloat = 8
    private static let accountDotHitSize: CGFloat = 16
    private static let selectedAccountRingWidth: CGFloat = 1.5
    private static let selectedAccountRingInset: CGFloat = -2.5

    /// Sits on the header line, so switching accounts never changes the page's height.
    private var claudeAccountPicker: some View {
        // The name and the All chip use different font sizes, so centring them leaves their bottoms uneven.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // The highlighted All chip already says it, so no label then.
            if !isShowingAllClaudeAccounts, let selected = selectedClaudeAccount {
                Text(selected.name)
                    .panelFont(size: 11, weight: .semibold)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
            }
            HStack(spacing: 2) {
                Button(action: { selectedClaudeAccountId = Self.allClaudeAccountsId }) {
                    Text("All")
                        .panelFont(size: 10, weight: .semibold)
                        .foregroundColor(isShowingAllClaudeAccounts ? TerminalColors.primaryText : TerminalColors.dimmedText)
                        .padding(.horizontal, 4)
                        .frame(height: Self.accountDotHitSize * panelScale)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(isShowingAllClaudeAccounts ? TerminalColors.hoverBackground : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "All accounts"))
                .accessibilityLabel(String(localized: "All accounts"))
                .accessibilityAddTraits(isShowingAllClaudeAccounts ? .isSelected : [])
                ForEach(claudeAccounts) { account in
                    let isSelected = !isShowingAllClaudeAccounts && account.id == selectedClaudeAccount?.id
                    Button(action: { selectedClaudeAccountId = account.id }) {
                        Circle()
                            .fill(account.color)
                            .frame(width: Self.accountDotSize * panelScale, height: Self.accountDotSize * panelScale)
                            .overlay {
                                if isSelected {
                                    Circle()
                                        .stroke(TerminalColors.primaryText, lineWidth: Self.selectedAccountRingWidth)
                                        .padding(Self.selectedAccountRingInset)
                                }
                            }
                            .frame(width: Self.accountDotHitSize * panelScale, height: Self.accountDotHitSize * panelScale)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(account.name)
                    .accessibilityLabel(account.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if showsToggle {
                providerToggle
            } else {
                Text(resolvedProvider.displayName)
                    .panelFont(size: 16, weight: .bold)
                    .foregroundColor(TerminalColors.primaryText)
                if let outage = outages[resolvedProvider] {
                    ProviderOutageDot(outage: outage, provider: resolvedProvider)
                }
            }

            Spacer()

            if let otherMac, !otherMacShares.isEmpty {
                OtherMacIcon(name: otherMac.name, spendRequirement: otherMacShares.lazy.compactMap(\.spendRequirement).first)
            }
            if resolvedTab == .provider(.claude), showsClaudeAccountPicker {
                claudeAccountPicker
            }
        }
    }

    /// What agents on another Mac add to the shown numbers.
    var otherMacShares: [OtherMacShare] {
        let shares: [OtherMacShare?] = switch resolvedTab {
        case .all: claudeAccounts.map(\.otherMacShare) + [otherMac?.codexShare]
        case .provider(.claude): isShowingAllClaudeAccounts ? claudeAccounts.map(\.otherMacShare) : [selectedClaudeAccount?.otherMacShare]
        case .provider(.codex): [otherMac?.codexShare]
        case .provider(.devin): []
        }
        return shares.compactMap { $0 }
    }

    private static let breakdownChevronSize: CGFloat = 9
    private static let accountRowIndent: CGFloat = 12

    /// Scrolls within the panel's fixed height once Claude's accounts are expanded.
    @ViewBuilder private var providerBreakdown: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(costsByProvider.filter { providersWithSpend.contains($0.provider) }, id: \.provider) { entry in
                    if entry.provider == .claude, canExpandClaudeAccounts {
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { isClaudeAccountsExpanded.toggle() }
                        } label: {
                            providerBreakdownRow(
                                name: entry.provider.displayName,
                                color: TerminalColors.claudeOrangeDeep,
                                report: entry.report,
                                isExpanded: isClaudeAccountsExpanded)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if isClaudeAccountsExpanded {
                            ForEach(claudeAccountsWithSpend) { account in
                                providerBreakdownRow(name: account.name, color: account.color, report: account.cost?.report(over: costWindow))
                                    .padding(.leading, Self.accountRowIndent * panelScale)
                            }
                        }
                    } else {
                        providerBreakdownRow(
                            name: entry.provider.displayName,
                            color: entry.provider == .claude ? TerminalColors.claudeOrangeDeep : entry.provider.accentColor,
                            report: entry.report)
                    }
                }
            }
            .padding(.top, 5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Scrolls within the panel's fixed height, which only fits a handful of accounts.
    @ViewBuilder private var claudeAccountBreakdown: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(claudeAccounts) { account in
                    providerBreakdownRow(name: account.name, color: account.color, report: account.cost?.report(over: costWindow))
                }
            }
            .padding(.top, 5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func costReport(for provider: AgentProvider) -> DailyCostReport? {
        switch provider {
        case .claude: claudeCostReport
        case .codex: codexCostStore.report(over: costWindow)
        case .devin: devinCostStore.report(over: costWindow)
        }
    }

    @ViewBuilder private func providerBreakdownRow(
        name: String, color: Color, report: DailyCostReport?, isExpanded: Bool? = nil) -> some View
    {
        if let report {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(name)
                    .panelFont(size: 13, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                if let isExpanded {
                    Image(systemName: "chevron.down")
                        .panelIcon(size: Self.breakdownChevronSize, weight: .semibold)
                        .foregroundColor(TerminalColors.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                }
                Spacer(minLength: 8)
                Text(Self.breakdownDetail(report))
                    .panelFont(size: 11)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
            }
        }
    }

    static func breakdownDetail(_ report: DailyCostReport) -> String {
        var parts = [
            CostStatFormatter.usd(report.windowCostUSD),
            report.countsSessions
                ? String(localized: "\(report.windowSessions) sessions")
                : String(localized: "\(CostStatFormatter.tokens(report.windowTokens)) toks"),
        ]
        if let topModel = report.topModel {
            parts.append(CostStatFormatter.modelName(topModel))
        }
        return parts.joined(separator: " · ")
    }

    private static func tabTitle(_ tab: UsageTab) -> String {
        switch tab {
        case .provider(let provider): provider.displayName
        case .all: String(localized: "All")
        }
    }

    private var providerToggle: some View {
        HStack(spacing: 4) {
            ForEach(tabs, id: \.self) { tab in
                Button(action: { selectedTab = tab }) {
                    HStack(spacing: 5) {
                        Text(Self.tabTitle(tab))
                            .panelFont(size: 14, weight: .semibold)
                            .foregroundColor(
                                resolvedTab == tab
                                    ? TerminalColors.primaryText
                                    : TerminalColors.dimmedText
                            )
                        if case .provider(let provider) = tab, let outage = outages[provider] {
                            ProviderOutageDot(outage: outage, provider: provider)
                        }
                    }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(resolvedTab == tab ? TerminalColors.hoverBackground : .clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, -6)
    }
}

private struct UsageProgressBar: View {
    let percentUsed: Int
    let color: Color
    var evenPercent: Double?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(TerminalColors.subtleBackground)
                RoundedRectangle(cornerRadius: 3)
                    .fill(color)
                    .frame(width: geometry.size.width * Double(min(max(percentUsed, 0), 100)) / 100)
                if let evenPercent {
                    UsagePaceTick(evenPercent: evenPercent)
                }
            }
        }
        .frame(height: 5)
    }
}

struct UsagePeriodRowView: View {
    let display: UsagePeriodDisplay

    @State private var isLabelHovered = false

    var body: some View {
        let color = display.isStale
            ? TerminalColors.dimmedText
            : TerminalColors.usageColor(forPercentUsed: display.percentUsed)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(display.title)
                    .panelFont(size: 14, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                if display.isStale {
                    Text("stale data")
                        .panelFont(size: 10)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                } else if let runOutText = display.runOutText, !isLabelHovered {
                    Text(runOutText)
                        .panelFont(size: 10)
                        .foregroundColor(TerminalColors.amber)
                        .lineLimit(1)
                        .accessibilityLabel(display.spokenTimes)
                } else if let resetText = display.resetText {
                    Text(resetText)
                        .panelFont(size: 10)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("\(display.percentUsed)%")
                    .panelFont(size: 11, weight: .semibold, design: .monospaced)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize()
            }
            .contentShape(Rectangle())
            .onHover { isLabelHovered = $0 }
            UsageProgressBar(percentUsed: display.percentUsed, color: color, evenPercent: display.evenPercent)
        }
    }
}

struct DevinNoQuotaPlanRowView: View {
    let planName: String?
    let isStale: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let planName {
                Text("\(planName) plan")
                    .panelFont(size: 14, weight: .semibold)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            Group {
                if isStale {
                    Text("stale data")
                } else {
                    Text("No daily or weekly quota")
                }
            }
                .panelFont(size: 10)
                .foregroundColor(TerminalColors.dimmedText)
                .lineLimit(1)
        }
    }
}

struct ExtraUsageRowView: View {
    let display: ExtraUsageDisplay

    var body: some View {
        let color = TerminalColors.usageColor(forPercentUsed: display.percentUsed)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Extra usage")
                    .panelFont(size: 14, weight: .semibold)
                    .foregroundColor(TerminalColors.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(verbatim: "\(Self.currency(display.usedUSD)) / \(Self.currency(display.monthlyLimitUSD))")
                    .panelFont(size: 10)
                    .foregroundColor(TerminalColors.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(display.percentUsed)%")
                    .panelFont(size: 11, weight: .semibold, design: .monospaced)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize()
            }
            UsageProgressBar(percentUsed: display.percentUsed, color: color)
        }
    }

    static func currency(_ value: Double) -> String {
        let fractionDigits = value == value.rounded() ? 0 : 2
        return value.formatted(
            .currency(code: "USD")
                .locale(Locale(identifier: "en_US"))
                .precision(.fractionLength(fractionDigits))
        )
    }
}

struct CodexCreditsRowView: View {
    let remainingUSD: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Extra usage")
                .panelFont(size: 14, weight: .semibold)
                .foregroundColor(TerminalColors.primaryText)
            HStack {
                Text(String(localized: "\(String(format: "$%.2f", remainingUSD)) remaining"))
                    .foregroundColor(TerminalColors.secondaryText)
                Spacer()
            }
            .panelFont(size: 10)
        }
    }
}
