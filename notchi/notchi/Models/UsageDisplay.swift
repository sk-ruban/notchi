import Foundation

nonisolated struct UsagePeriodDisplay: Equatable {
    let title: String
    let percentUsed: Int
    let resetText: String?
    var isStale: Bool = false
    /// Where even use would be by now, in percent.
    var evenPercent: Double?
    /// When the limit runs out at the current speed. Nil when it lasts until the reset.
    var runOutText: String?

    /// VoiceOver can't hover to swap the run-out time for the reset time, so it reads both.
    var spokenTimes: String {
        [runOutText, resetText].compactMap { $0 }.formatted(.list(type: .and, width: .narrow))
    }
}

nonisolated struct ExtraUsageDisplay: Equatable {
    let usedUSD: Double
    let monthlyLimitUSD: Double

    var percentUsed: Int {
        guard monthlyLimitUSD > 0 else { return 0 }
        return min(max(Int((usedUSD / monthlyLimitUSD * 100).rounded()), 0), 100)
    }
}

nonisolated enum UsageMetrics {
    static func periodDisplay(title: String, usage: QuotaPeriod?, isStale: Bool = false) -> UsagePeriodDisplay? {
        guard let usage else { return nil }
        let resetText = usage.formattedResetTime.map { String(localized: "resets in \($0)") }
        let pace = isStale ? nil : UsagePace(usage: usage)
        return UsagePeriodDisplay(
            title: title,
            percentUsed: min(max(usage.usagePercentage, 0), 100),
            resetText: resetText,
            isStale: isStale,
            evenPercent: pace?.evenPercent,
            runOutText: pace?.formattedRunOutTime.map { String(localized: "out in \($0)") }
        )
    }

    static func claudeHasData(usage: QuotaPeriod?, weeklyUsage: QuotaPeriod?, modelUsage: QuotaPeriod?, extraUsage: ExtraUsage?) -> Bool {
        usage != nil || weeklyUsage != nil || modelUsage != nil || extraUsageDisplay(extraUsage) != nil
    }

    static func codexHasData(usage: QuotaPeriod?, weeklyUsage: QuotaPeriod?) -> Bool {
        usage != nil || weeklyUsage != nil
    }

    static func extraUsageDisplay(_ extraUsage: ExtraUsage?) -> ExtraUsageDisplay? {
        guard let extraUsage,
              extraUsage.isEnabled,
              let monthlyLimit = extraUsage.monthlyLimit, monthlyLimit > 0,
              let usedCredits = extraUsage.usedCredits else {
            return nil
        }
        return ExtraUsageDisplay(
            usedUSD: usedCredits / centsPerDollar,
            monthlyLimitUSD: monthlyLimit / centsPerDollar
        )
    }

    // The OAuth usage endpoint reports extra_usage credits in cents.
    private static let centsPerDollar = 100.0
}
