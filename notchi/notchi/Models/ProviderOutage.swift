import Foundation

/// Trouble a provider reports on its own public status page.
nonisolated struct ProviderOutage: Equatable, Sendable {
    enum Severity: Int, Comparable, Sendable {
        /// Slow, or failing for some requests or models.
        case degraded
        case down

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let severity: Severity
    /// Nil when the status page doesn't say.
    let since: Date?

    func title(for provider: AgentProvider) -> String {
        let name = provider == .claude ? "Claude Code" : provider.displayName
        return switch severity {
        case .degraded: String(localized: "\(name) is having problems")
        case .down: String(localized: "\(name) is down")
        }
    }

    /// Names the day too once the outage is older than today, so "14:20" never means yesterday's.
    func sinceText(now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let since else { return nil }
        let time = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        let isToday = calendar.isDate(since, inSameDayAs: now)
        return String(localized: "since \(since.formatted(isToday ? time : time.weekday(.abbreviated)))")
    }
}
