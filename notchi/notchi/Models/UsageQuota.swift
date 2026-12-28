import Foundation

nonisolated struct UsageResponse: Decodable {
    let fiveHour: QuotaPeriod?
    let sevenDay: QuotaPeriod?
    let sevenDayOpus: QuotaPeriod?
    let sevenDaySonnet: QuotaPeriod?
    let extraUsage: ExtraUsage?
    let limits: [UsageLimitEntry]?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case sevenDayOpus = "seven_day_opus"
        case sevenDaySonnet = "seven_day_sonnet"
        case extraUsage = "extra_usage"
        case limits
    }

    /// Each model's own weekly limit; the first is the one the usage page shows.
    var modelWeeklies: [ModelQuota] {
        let scoped = (limits ?? []).filter { $0.kind == "weekly_scoped" && $0.scope?.model != nil }.map { entry in
            ModelQuota(
                name: entry.scope?.model?.displayName ?? String(localized: "Model"),
                period: QuotaPeriod(utilization: entry.percent, resetsAt: entry.resetsAt, windowLength: QuotaWindow.weekly)
            )
        }
        guard scoped.isEmpty else { return scoped }
        return [
            sevenDayOpus.map { ModelQuota(name: "Opus", period: $0.lasting(QuotaWindow.weekly)) },
            sevenDaySonnet.map { ModelQuota(name: "Sonnet", period: $0.lasting(QuotaWindow.weekly)) },
        ].compactMap { $0 }
    }
}

nonisolated struct ModelQuota: Equatable, Sendable {
    let name: String
    let period: QuotaPeriod
}

nonisolated struct UsageLimitEntry: Decodable {
    let kind: String
    let percent: Double
    let resetsAt: String?
    let scope: Scope?

    struct Scope: Decodable {
        let model: Model?

        struct Model: Decodable {
            let displayName: String?

            enum CodingKeys: String, CodingKey {
                case displayName = "display_name"
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case percent
        case resetsAt = "resets_at"
        case scope
    }
}

nonisolated struct ExtraUsage: Codable, Equatable {
    let isEnabled: Bool
    let monthlyLimit: Double?
    let usedCredits: Double?
    let utilization: Double?

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case monthlyLimit = "monthly_limit"
        case usedCredits = "used_credits"
        case utilization
    }
}

nonisolated enum QuotaWindow {
    static let session: TimeInterval = 5 * 3_600
    static let daily: TimeInterval = 86_400
    static let weekly: TimeInterval = 7 * daily
}

nonisolated struct QuotaPeriod: Codable, Equatable, Sendable {
    let utilization: Double
    let resetsAt: String?
    /// Seconds from one reset to the next, when known.
    var windowLength: TimeInterval?

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
        case windowLength = "window_length"
    }

    var usagePercentage: Int {
        Int(utilization.rounded())
    }

    var resetDate: Date? {
        guard let resetsAt else { return nil }
        return ISO8601Timestamps.date(from: resetsAt)
    }

    var isExpired: Bool {
        guard let resetDate else { return true }
        return resetDate <= Date()
    }

    var formattedResetTime: String? {
        guard let resetDate else { return nil }
        let now = Date()
        guard resetDate > now else { return nil }

        return Self.formattedDuration(resetDate.timeIntervalSince(now))
    }

    static func formattedDuration(_ interval: TimeInterval) -> String? {
        let hours = Int(interval) / 3600

        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropAll
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = hours >= 48 ? [.day, .hour] : (hours > 0 ? [.hour, .minute] : [.minute])
        return formatter.string(from: max(interval, 60))
    }
}

extension QuotaPeriod {
    nonisolated init(utilization: Double, resetDate: Date?, windowLength: TimeInterval? = nil) {
        self.utilization = utilization
        self.resetsAt = resetDate.map { ISO8601Timestamps.fractional.string(from: $0) }
        self.windowLength = windowLength
    }

    nonisolated func lasting(_ windowLength: TimeInterval) -> QuotaPeriod {
        var period = self
        period.windowLength = windowLength
        return period
    }
}
