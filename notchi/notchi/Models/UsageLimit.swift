import Foundation

/// One of a provider's usage limits, as the heads-up watches it.
nonisolated struct UsageLimit: Equatable, Sendable {
    enum Kind: Hashable, Sendable {
        case session
        case daily
        case weekly
        /// A model's own weekly limit.
        case weeklyModel(String)

        fileprivate var id: String {
            switch self {
            case .session: "session"
            case .daily: "daily"
            case .weekly: "weekly"
            case .weeklyModel(let name): "weekly.\(name)"
            }
        }
    }

    let provider: AgentProvider
    let kind: Kind
    let usage: QuotaPeriod
    var accountId: String?
    /// Whose limit it is, when more than one provider or account is being watched.
    var ownerName: String?

    var id: String {
        [provider.rawValue, accountId, kind.id].compactMap { $0 }.joined(separator: ".")
    }

    /// Never says 0% while a sliver is left.
    var percentLeft: Int {
        max(100 - usage.usagePercentage, 1)
    }

    var title: String {
        switch kind {
        case .session: String(localized: "\(percentLeft)% of your session left")
        case .daily: String(localized: "\(percentLeft)% of your daily limit left")
        case .weekly: String(localized: "\(percentLeft)% of your weekly limit left")
        case .weeklyModel(let name): String(localized: "\(percentLeft)% of your weekly \(name) limit left")
        }
    }

    var resetText: String? {
        guard let time = usage.formattedResetTime else { return nil }
        guard let ownerName else { return String(localized: "Resets in \(time)") }
        return String(localized: "\(ownerName) resets in \(time)")
    }
}
