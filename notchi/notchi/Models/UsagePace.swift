import Foundation

/// How a limit's use compares with spreading it evenly until the reset.
nonisolated struct UsagePace: Equatable {
    /// Percent of the limit that even use would have reached by now.
    let evenPercent: Double
    /// Time until the limit is used up at the current speed, or nil when it lasts until the reset.
    let runsOutIn: TimeInterval?

    /// Percentages arrive as whole numbers, so right after a reset they are too coarse to judge a speed from.
    private static let minimumElapsedFraction = 0.03
    private static let fullPercent = 100.0

    init?(usage: QuotaPeriod, now: Date = Date()) {
        guard let windowLength = usage.windowLength, let resetDate = usage.resetDate,
              usage.utilization < Self.fullPercent else { return nil }
        let remaining = resetDate.timeIntervalSince(now)
        let elapsed = windowLength - remaining
        guard remaining > 0, elapsed >= windowLength * Self.minimumElapsedFraction else { return nil }

        evenPercent = elapsed / windowLength * Self.fullPercent
        let runsOutIn = (Self.fullPercent - usage.utilization) * elapsed / usage.utilization
        self.runsOutIn = usage.utilization > 0 && runsOutIn < remaining ? runsOutIn : nil
    }

    var formattedRunOutTime: String? {
        runsOutIn.flatMap(QuotaPeriod.formattedDuration)
    }
}
