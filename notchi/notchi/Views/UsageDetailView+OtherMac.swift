import SwiftUI

extension UsageDetailView {
    /// Adds what the agents on another Mac use: to the account it's the same as, else as accounts of their own.
    /// - Parameters:
    ///   - colors: the ones the accounts on this Mac have.
    ///   - fallback: what the page shows by itself when no account runs notchi. Next to another Mac's, it has to
    ///     be listed to still count.
    static func accounts(
        _ here: [ClaudeAccountUsage],
        colors: [ClaudeAccountColor],
        fallback: ClaudeAccountUsage,
        with service: T3RemoteService
    ) -> [ClaudeAccountUsage] {
        let usage = service.usage
        let there = usage.claudeAccounts
        let withOtherMac = here.map { account in
            guard let same = there.first(where: { $0.localAccountKey == account.id }) else { return account }
            return ClaudeAccountUsage(
                id: account.id,
                name: account.name,
                color: account.color,
                usage: account.usage,
                cost: account.cost,
                otherMacShare: OtherMacShare(of: same, in: service)
            )
        }
        let unusedColors = ClaudeAccountColor.allCases.filter { !colors.contains($0) }
        let palette = unusedColors.isEmpty ? ClaudeAccountColor.allCases : unusedColors
        let onlyThere = there
            .filter { $0.localAccountKey == nil && (usage.limits(of: $0) != nil || usage.costStore(for: $0)?.buckets.isEmpty == false) }
            .enumerated()
            .map { index, account in
                ClaudeAccountUsage(
                    id: otherMacIdPrefix + account.id,
                    name: account.name ?? service.machineName ?? AgentProvider.claude.displayName,
                    color: palette[index % palette.count].color,
                    usage: nil,
                    cost: usage.costStore(for: account),
                    otherMacShare: OtherMacShare(of: account, in: service)
                )
            }
        let isFallbackMissing = here.isEmpty && !onlyThere.isEmpty
            && (fallback.usage?.hasUsageData == true || fallback.cost?.buckets.isEmpty == false)
        return (isFallbackMissing ? [fallback] : withOtherMac) + onlyThere
    }

    // T3 Code's names for its agents must not collide with this Mac's folders.
    private static let otherMacIdPrefix = "t3-code/"
}

extension UsageDetailView.OtherMacShare {
    init(of account: T3RemoteClaudeAccount, in service: T3RemoteService) {
        periods = service.usage.limits(of: account)?.periods(isConnected: service.status == .connected) ?? []
        spendRequirement = service.usage.spendRequirement(of: account)
    }
}

extension UsageDetailView.OtherMac {
    init?(_ service: T3RemoteService) {
        guard let name = service.machineName else { return nil }
        let usage = service.usage
        self.name = name
        codexShare = usage.codexLimits != nil || usage.isCodexCounted
            ? .init(
                periods: usage.codexLimits?.periods(isConnected: service.status == .connected) ?? [],
                spendRequirement: usage.codexSpendRequirement
            )
            : nil
    }
}
