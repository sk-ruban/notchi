import Foundation
import Observation

/// What the agents on another Mac use of their plans and spend, sorted into accounts so that one both Macs
/// use shows once.
@MainActor
@Observable
final class T3RemoteUsage {
    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    /// What the user can do to have an agent's spend counted.
    enum SpendRequirement: Equatable {
        /// The sign-in may not read it.
        case pairAgain
        /// T3 Code asks before it counts an agent.
        case showInUsage
    }

    private(set) var claudeAccounts: [T3RemoteClaudeAccount] = []
    /// Whether the sign-in covers spend; known once connected.
    var canReadSpend = true
    /// nil until T3 Code has listed them.
    private var agents: [T3RemoteAgent]?
    private var countedFolders: Set<T3RemoteSpend.Folder> = []
    private var undecidedAgentIds: Set<String> = []
    /// One per account that only the other Mac uses. A shared account's spend goes to its store on this Mac.
    private var costStores: [T3RemoteClaudeAccount.ID: CostHistoryStore] = [:]
    @ObservationIgnored private var signIns: [String: ClaudeSignIn] = [:]
    @ObservationIgnored private var owner = ""

    private let spendStore: T3RemoteSpendStore
    private let calendar: Calendar
    private let readSignIns: @MainActor () async -> [String: ClaudeSignIn]
    private let refreshLocalCosts: @MainActor () -> Void

    init(
        spendStore: T3RemoteSpendStore = .shared,
        calendar: Calendar = .autoupdatingCurrent,
        readSignIns: @escaping @MainActor () async -> [String: ClaudeSignIn] = { await T3RemoteUsage.signInsOnThisMac() },
        refreshLocalCosts: @escaping @MainActor () -> Void = {
            ClaudeCostStores.shared.refreshAdditionalSpend()
            Task { await CostHistoryStore.sharedCodex.refreshAdditionalSpend() }
        }
    ) {
        self.spendStore = spendStore
        self.calendar = calendar
        self.readSignIns = readSignIns
        self.refreshLocalCosts = refreshLocalCosts
    }

    // MARK: - What T3 Code sends

    /// Brings back what was saved about the T3 Code notchi is paired with.
    func open(owner: String) async {
        self.owner = owner
        canReadSpend = true
        let accounts = await spendStore.open(owner: owner)
        guard !Task.isCancelled else { return }
        agents = nil
        claudeAccounts = accounts
        countedFolders = spendStore.countedFolders
        undecidedAgentIds = []
        syncCostStores()
    }

    func update(_ agents: [T3RemoteAgent]) async {
        // The files are read again only when they could match differently: the list also comes for every new limit.
        if agents.map(\.signIn) != self.agents?.map(\.signIn) {
            signIns = await readSignIns()
            guard !Task.isCancelled else { return }
        }
        self.agents = agents
        if sortAccounts() {
            refreshCosts()
        }
    }

    func record(_ spend: T3RemoteSpend) async {
        let isNew = await spendStore.record(spend, owner: owner, calendar: calendar)
        guard !Task.isCancelled else { return }
        countedFolders = spendStore.countedFolders
        undecidedAgentIds = spend.undecidedAgentIds
        if sortAccounts() || isNew {
            refreshCosts()
        }
    }

    /// Notchi may have been turned on or off for an account on this Mac, or its sign-in changed.
    func localAccountsDidChange() async {
        guard agents != nil else { return }
        signIns = await readSignIns()
        if sortAccounts() {
            refreshCosts()
        }
    }

    func forget() {
        owner = ""
        agents = nil
        claudeAccounts = []
        countedFolders = []
        undecidedAgentIds = []
        spendStore.clear()
        syncCostStores()
        refreshCosts()
    }

    /// Returns whether an account changed.
    private func sortAccounts() -> Bool {
        // Until T3 Code lists its agents, the saved accounts are the best guess.
        guard let agents else { return false }
        var accounts = T3RemoteClaudeAccount.accounts(of: agents, signIns: signIns)
        // Spend no agent accounts for still belongs in the totals.
        let unclaimed = Set(countedFolders.filter { $0.provider == .claude }.map(\.path)).subtracting(accounts.flatMap(\.folders))
        if !unclaimed.isEmpty {
            accounts.append(T3RemoteClaudeAccount(agentIds: [], folders: unclaimed))
        }
        guard accounts != claudeAccounts else { return false }
        claudeAccounts = accounts
        spendStore.setClaudeAccounts(accounts)
        syncCostStores()
        return true
    }

    // MARK: - Costs

    private func syncCostStores() {
        let ids = Set(claudeAccounts.filter { $0.localAccountKey == nil }.map(\.id))
        costStores.filter { !ids.contains($0.key) }.values.forEach { $0.stop() }
        costStores = costStores.filter { ids.contains($0.key) }
        for id in ids where costStores[id] == nil {
            let store = CostHistoryStore(calendar: calendar) { [spendStore] _ in spendStore.claudeBuckets(ofAccount: id) }
            costStores[id] = store
            store.start()
        }
    }

    private func refreshCosts() {
        for store in costStores.values {
            Task { await store.refreshAdditionalSpend() }
        }
        refreshLocalCosts()
    }

    func costStore(for account: T3RemoteClaudeAccount) -> CostHistoryStore? {
        costStores[account.id]
    }

    func spendRequirement(of account: T3RemoteClaudeAccount) -> SpendRequirement? {
        spendRequirement(of: (agents ?? []).filter { account.agentIds.contains($0.instanceId) })
    }

    var codexSpendRequirement: SpendRequirement? {
        // T3 Code lists Codex even where nobody uses it.
        spendRequirement(of: agentsWithLimits.filter { $0.provider == .codex })
    }

    var isCodexCounted: Bool {
        countedFolders.contains { $0.provider == .codex }
    }

    /// nil when all of it is counted, or the user chose not to have the rest counted.
    private func spendRequirement(of agents: [T3RemoteAgent]) -> SpendRequirement? {
        guard canReadSpend else { return .pairAgain }
        let isMissing = agents.contains { agent in
            undecidedAgentIds.contains(agent.instanceId) && !(agent.folder.map(countedFolders.contains) ?? false)
        }
        return isMissing ? .showInUsage : nil
    }

    // MARK: - Limits

    /// The newest any of the account's agents read.
    func limits(of account: T3RemoteClaudeAccount) -> T3RemoteAgent.Limits? {
        agentsWithLimits.filter { account.agentIds.contains($0.instanceId) }
            .compactMap(\.usageLimits)
            .max { $0.checkedAt < $1.checkedAt }
    }

    /// Those of the first Codex agent, as the usage page only has room for one.
    var codexLimits: T3RemoteAgent.Limits? {
        agentsWithLimits.first { $0.provider == .codex }?.usageLimits
    }

    private var agentsWithLimits: [T3RemoteAgent] {
        (agents ?? []).filter { $0.enabled && $0.usageLimits?.windows.isEmpty == false }
    }

    // MARK: - This Mac's accounts

    static func signInsOnThisMac() async -> [String: ClaudeSignIn] {
        let accounts = ClaudeAccountStore.shared
        return await signIns(in: accounts.accounts.filter(\.isNotchiEnabled).map { ($0.key, accounts.settingsFile(for: $0)) })
    }

    @concurrent
    private nonisolated static func signIns(in files: [(key: String, url: URL)]) async -> [String: ClaudeSignIn] {
        files.reduce(into: [:]) { signIns, file in signIns[file.key] = ClaudeSignIn(settingsFile: file.url) }
    }
}
