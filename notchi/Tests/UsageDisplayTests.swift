import XCTest
@testable import notchi

final class UsageDisplayTests: XCTestCase {
    private let futureReset = Date(timeIntervalSince1970: 4_102_444_800)

    func testFormattedResetTimeUsesMinutesUnderAnHour() {
        let usage = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSinceNow: 30 * 60 + 30))
        XCTAssertEqual(usage.formattedResetTime, "30m")
    }

    func testFormattedResetTimeUsesHoursAndMinutesUnder48Hours() {
        let usage = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSinceNow: 5 * 3600 + 30 * 60 + 30))
        XCTAssertEqual(usage.formattedResetTime, "5h 30m")
    }

    func testFormattedResetTimeUsesDaysAndHoursAtOrAbove48Hours() {
        let usage = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSinceNow: 50 * 3600 + 5 * 60))
        XCTAssertEqual(usage.formattedResetTime, "2d 2h")
    }

    func testFormattedResetTimeOmitsHoursAtExactDayBoundary() {
        let usage = QuotaPeriod(utilization: 10, resetDate: Date(timeIntervalSinceNow: 72 * 3600 + 5 * 60))
        XCTAssertEqual(usage.formattedResetTime, "3d")
    }

    func testPeriodDisplayReturnsNilWhenNoUsage() {
        XCTAssertNil(UsageMetrics.periodDisplay(title: "Session", usage: nil))
    }

    func testPeriodDisplayIncludesResetTextWhenResetInFuture() {
        let usage = QuotaPeriod(utilization: 58, resetDate: futureReset)

        let display = UsageMetrics.periodDisplay(title: "Weekly", usage: usage)

        XCTAssertEqual(display?.title, "Weekly")
        XCTAssertEqual(display?.percentUsed, 58)
        XCTAssertEqual(display?.resetText?.hasPrefix("resets in "), true)
    }

    func testPeriodDisplayOmitsResetTextWhenExpired() {
        let usage = QuotaPeriod(utilization: 90, resetDate: Date(timeIntervalSince1970: 1_000))

        let display = UsageMetrics.periodDisplay(title: "Session", usage: usage)

        XCTAssertEqual(display?.percentUsed, 90)
        XCTAssertNil(display?.resetText)
    }

    func testPeriodDisplayClampsUtilizationAboveQuota() {
        let usage = QuotaPeriod(utilization: 137, resetDate: futureReset)

        XCTAssertEqual(UsageMetrics.periodDisplay(title: "Session", usage: usage)?.percentUsed, 100)
    }

    func testPeriodDisplayDefaultsToFreshAndCarriesStaleFlag() {
        let usage = QuotaPeriod(utilization: 20, resetDate: futureReset)

        XCTAssertEqual(UsageMetrics.periodDisplay(title: "Weekly", usage: usage)?.isStale, false)
        XCTAssertEqual(UsageMetrics.periodDisplay(title: "Weekly", usage: usage, isStale: true)?.isStale, true)
    }

    private func fastSession() -> QuotaPeriod {
        // 80% gone in 2 of 5 hours; the half minute keeps both countdowns away from a minute boundary.
        QuotaPeriod(utilization: 80, resetDate: Date(timeIntervalSinceNow: 3 * 3600 - 30), windowLength: 5 * 3600)
    }

    func testPeriodDisplaySaysWhenAFastLimitRunsOut() throws {
        let display = try XCTUnwrap(UsageMetrics.periodDisplay(title: "Session", usage: fastSession()))

        XCTAssertEqual(try XCTUnwrap(display.evenPercent), 40.17, accuracy: 0.1)
        XCTAssertEqual(display.runOutText, "out in 30m")
    }

    func testVoiceOverHearsBothTheRunOutAndTheResetTime() throws {
        let display = try XCTUnwrap(UsageMetrics.periodDisplay(title: "Session", usage: fastSession()))

        XCTAssertEqual(display.spokenTimes, "out in 30m, resets in 2h 59m")
    }

    func testPeriodDisplayHasNoPaceWhenStale() throws {
        let display = try XCTUnwrap(UsageMetrics.periodDisplay(title: "Session", usage: fastSession(), isStale: true))

        XCTAssertNil(display.evenPercent)
        XCTAssertNil(display.runOutText)
    }

    func testExtraUsageDisplayReturnsNilWhenDisabled() {
        let extra = ExtraUsage(isEnabled: false, monthlyLimit: 20, usedCredits: 4.2, utilization: nil)
        XCTAssertNil(UsageMetrics.extraUsageDisplay(extra))
    }

    func testExtraUsageDisplayReturnsNilWhenLimitMissing() {
        let extra = ExtraUsage(isEnabled: true, monthlyLimit: nil, usedCredits: 4.2, utilization: nil)
        XCTAssertNil(UsageMetrics.extraUsageDisplay(extra))
    }

    func testExtraUsageDisplayConvertsCentsToDollarsAndComputesPercentUsed() {
        let extra = ExtraUsage(isEnabled: true, monthlyLimit: 2000, usedCredits: 313, utilization: 15.65)

        let display = UsageMetrics.extraUsageDisplay(extra)

        XCTAssertEqual(display?.usedUSD, 3.13)
        XCTAssertEqual(display?.monthlyLimitUSD, 20)
        XCTAssertEqual(display?.percentUsed, 16)
    }

    func testExtraUsageDisplayShowsThousandDollarLimitForHundredThousandCents() {
        let extra = ExtraUsage(isEnabled: true, monthlyLimit: 100_000, usedCredits: 0, utilization: 0)

        let display = UsageMetrics.extraUsageDisplay(extra)

        XCTAssertEqual(display?.monthlyLimitUSD, 1000)
        XCTAssertEqual(display?.percentUsed, 0)
    }

    func testClaudeHasDataTrueWhenAnyPeriodOrExtraUsagePresent() {
        let usage = QuotaPeriod(utilization: 10, resetDate: futureReset)
        let extra = ExtraUsage(isEnabled: true, monthlyLimit: 20, usedCredits: 5, utilization: nil)

        XCTAssertTrue(UsageMetrics.claudeHasData(usage: usage, weeklyUsage: nil, modelUsage: nil, extraUsage: nil))
        XCTAssertTrue(UsageMetrics.claudeHasData(usage: nil, weeklyUsage: usage, modelUsage: nil, extraUsage: nil))
        XCTAssertTrue(UsageMetrics.claudeHasData(usage: nil, weeklyUsage: nil, modelUsage: nil, extraUsage: extra))
    }

    func testClaudeHasDataTrueForModelOnlyData() {
        let model = QuotaPeriod(utilization: 0, resetDate: nil)
        XCTAssertTrue(UsageMetrics.claudeHasData(usage: nil, weeklyUsage: nil, modelUsage: model, extraUsage: nil))
    }

    func testClaudeHasDataFalseWhenNoUsableData() {
        let disabledExtra = ExtraUsage(isEnabled: false, monthlyLimit: 20, usedCredits: 5, utilization: nil)
        XCTAssertFalse(UsageMetrics.claudeHasData(usage: nil, weeklyUsage: nil, modelUsage: nil, extraUsage: disabledExtra))
    }

    func testCodexHasDataReflectsPeriodPresence() {
        let usage = QuotaPeriod(utilization: 10, resetDate: futureReset)
        XCTAssertTrue(UsageMetrics.codexHasData(usage: usage, weeklyUsage: nil))
        XCTAssertTrue(UsageMetrics.codexHasData(usage: nil, weeklyUsage: usage))
        XCTAssertFalse(UsageMetrics.codexHasData(usage: nil, weeklyUsage: nil))
    }

    func testCurrencyFormatsWholeFractionalAndGroupedAmounts() {
        XCTAssertEqual(ExtraUsageRowView.currency(20), "$20")
        XCTAssertEqual(ExtraUsageRowView.currency(4.2), "$4.20")
        XCTAssertEqual(ExtraUsageRowView.currency(1000), "$1,000")
        XCTAssertEqual(ExtraUsageRowView.currency(1234.5), "$1,234.50")
    }

    func testTokenFormatterUsesCompactSuffixes() {
        XCTAssertEqual(CostStatFormatter.tokens(4_300_000_000), "4.3B")
        XCTAssertEqual(CostStatFormatter.tokens(221_000_000), "221M")
        XCTAssertEqual(CostStatFormatter.tokens(950), "950")
    }

    func testUsdFormatterTwoDecimalsWithThousands() {
        XCTAssertEqual(CostStatFormatter.usd(3638.66), "$3,638.66")
        XCTAssertEqual(CostStatFormatter.usd(174.41), "$174.41")
    }

    func testGptNamesLongerThanBaselineDropThePrefix() {
        XCTAssertEqual(CostStatFormatter.modelName("gpt-5.6-sol"), "5.6-sol")
        XCTAssertEqual(CostStatFormatter.modelName("gpt-5.5-pro"), "5.5-pro")
        XCTAssertEqual(CostStatFormatter.modelName("gpt-5-codex"), "5-codex")
    }

    func testShortGptNamesKeepThePrefix() {
        XCTAssertEqual(CostStatFormatter.modelName("gpt-5.5"), "GPT-5.5")
        XCTAssertEqual(CostStatFormatter.modelName("swe-1-7"), "SWE-1.7")
        XCTAssertEqual(CostStatFormatter.modelName("swe-1-7-medium"), "SWE-1.7")
        XCTAssertEqual(CostStatFormatter.modelName("swe-1-6-slow"), "SWE-1.6")
        XCTAssertEqual(CostStatFormatter.modelName("swe-check"), "SWE Check")
        XCTAssertEqual(CostStatFormatter.modelName("gpt-5.4"), "GPT-5.4")
        XCTAssertEqual(CostStatFormatter.modelName("gpt-5"), "GPT-5")
    }

    func testDevinSessionWithNoModeIsNamedPreview() {
        // Devin leaves the mode empty for a research-preview agent, which the ledger records as `unknownMode`.
        XCTAssertEqual(CostStatFormatter.modelName(DevinCloudSpendLedger.unknownMode), "Preview")
    }

    func testDevinNormalModeIsNamedAgent() {
        XCTAssertEqual(CostStatFormatter.modelName("normal"), "Agent")
    }

    func testDevinFastUltraModeCapitalizesBothWords() {
        XCTAssertEqual(CostStatFormatter.modelName("fast-ultra"), "Fast Ultra")
    }

    func testSingleWordDevinModesAreCapitalized() {
        XCTAssertEqual(CostStatFormatter.modelName("fusion"), "Fusion")
        XCTAssertEqual(CostStatFormatter.modelName("fast"), "Fast")
        XCTAssertEqual(CostStatFormatter.modelName("lite"), "Lite")
        XCTAssertEqual(CostStatFormatter.modelName("ultra"), "Ultra")
    }

    func testDevinSwe2ModesShareTheCliModelsName() {
        // The CLI logs models with the same ids, and their spend lands in the same report.
        XCTAssertEqual(CostStatFormatter.modelName("swe-2-high"), "SWE-2")
    }

    func testClaudeNamesAreUnaffectedByGptShortening() {
        XCTAssertEqual(CostStatFormatter.modelName("claude-opus-4-8"), "Opus 4.8")
        XCTAssertEqual(CostStatFormatter.modelName("claude-fable-5"), "Fable 5")
    }
}
