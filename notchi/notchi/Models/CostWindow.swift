import Foundation

/// How far back the cost chart reaches. The raw value is its length in days.
nonisolated enum CostWindow: Int, CaseIterable, Sendable {
    case month = 30
    case quarter = 90
    case year = 365

    /// A year of single days would be too thin to tell apart.
    var barUnit: Calendar.Component { self == .year ? .weekOfYear : .day }

    /// The window a click on the current one switches to.
    var next: CostWindow {
        switch self {
        case .month: .quarter
        case .quarter: .year
        case .year: .month
        }
    }

    func start(today: Date, calendar: Calendar) -> Date {
        DailyCostReport.windowStart(days: rawValue, today: today, calendar: calendar)
    }

    var costTitle: String {
        switch self {
        case .month: String(localized: "30d")
        case .quarter: String(localized: "90d")
        case .year: String(localized: "1y")
        }
    }

    var tokensTitle: String {
        switch self {
        case .month: String(localized: "30d toks")
        case .quarter: String(localized: "90d toks")
        case .year: String(localized: "1y toks")
        }
    }

    var sessionsTitle: String {
        switch self {
        case .month: String(localized: "30d sessions")
        case .quarter: String(localized: "90d sessions")
        case .year: String(localized: "1y sessions")
        }
    }
}
