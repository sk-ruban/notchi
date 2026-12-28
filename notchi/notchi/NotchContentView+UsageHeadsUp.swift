import SwiftUI

extension NotchContentView {
    struct ClaudeUsageOwner {
        var accountId: String?
        var name: String?
        let usage: ClaudeUsageService
    }

    /// During a heads-up the ring shows the limit it's about, not the one it usually tracks.
    static func ringContent(headsUp: UsageLimit?, usual: CollapsedRingContent?) -> CollapsedRingContent? {
        headsUp.map { .percentage(100 - $0.percentLeft) } ?? usual
    }

    /// Every limit with a current reading. Old readings are left out: they can't say what's left now.
    static func watchedUsageLimits(
        claude: [ClaudeUsageOwner],
        codex: CodexUsageService,
        devin: DevinUsageService
    ) -> [UsageLimit] {
        let claudeLimits = claude.flatMap { owner -> [UsageLimit] in
            let usage = owner.usage
            func limit(_ kind: UsageLimit.Kind, _ period: QuotaPeriod?, isStale: Bool) -> UsageLimit? {
                guard let period, !isStale else { return nil }
                return UsageLimit(provider: .claude, kind: kind, usage: period, accountId: owner.accountId, ownerName: owner.name)
            }
            let modelName = usage.currentModelUsageName ?? String(localized: "Model")
            return [
                limit(.session, usage.currentUsage, isStale: usage.isUsageStale),
                limit(.weekly, usage.currentWeeklyUsage, isStale: usage.isWeeklyUsageHeldOver),
                limit(.weeklyModel(modelName), usage.currentModelUsage, isStale: usage.isWeeklyUsageHeldOver),
            ].compactMap { $0 } + usage.otherModelUsages.compactMap {
                limit(.weeklyModel($0.name), $0.period, isStale: usage.isWeeklyUsageHeldOver)
            }
        }
        let codexLimits = codex.isUsageStale ? [] : [
            codex.currentUsage.map { UsageLimit(provider: .codex, kind: .session, usage: $0) },
            codex.currentWeeklyUsage.map { UsageLimit(provider: .codex, kind: .weekly, usage: $0) },
        ].compactMap { $0 }
        let devinLimits = devin.isUsageStale ? [] : [
            devin.currentUsage.map { UsageLimit(provider: .devin, kind: .daily, usage: $0) },
            devin.currentWeeklyUsage.map { UsageLimit(provider: .devin, kind: .weekly, usage: $0) },
        ].compactMap { $0 }

        let limits = claudeLimits + codexLimits + devinLimits
        guard Set(limits.map(\.provider)).count > 1 else { return limits }
        return limits.map { limit in
            var limit = limit
            limit.ownerName = [limit.provider.displayName, limit.ownerName].compactMap { $0 }.joined(separator: " ")
            return limit
        }
    }
}
