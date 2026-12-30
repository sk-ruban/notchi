import Foundation

/// A Claude account T3 Code uses on another Mac.
nonisolated struct T3RemoteClaudeAccount: Codable, Equatable, Sendable, Identifiable {
    /// T3 Code's names for the agents signed in to it.
    var agentIds: [String]
    var name: String?
    /// Where those agents keep their sessions.
    var folders: Set<String>
    /// The account on this Mac that is the same one, if any.
    var localAccountKey: String?

    var id: String { agentIds.first ?? "" }
}

nonisolated extension T3RemoteClaudeAccount {
    /// - Parameter signIns: who this Mac's accounts are signed in as, by their key.
    static func accounts(of agents: [T3RemoteAgent], signIns: [String: ClaudeSignIn]) -> [T3RemoteClaudeAccount] {
        var agentsByAccount: [[T3RemoteAgent]] = []
        for agent in agents where agent.enabled && agent.provider == .claude {
            if let index = agentsByAccount.firstIndex(where: { $0.contains(where: agent.sharesAccount) }) {
                agentsByAccount[index].append(agent)
            } else {
                agentsByAccount.append([agent])
            }
        }
        let signIns = signIns.sorted { $0.key < $1.key }
        var accounts = agentsByAccount.map { agents in
            T3RemoteClaudeAccount(
                agentIds: agents.map(\.instanceId),
                name: agents.compactMap(\.displayName).first,
                folders: Set(agents.compactMap(\.folder?.path)),
                localAccountKey: signIns.first { local in agents.contains { $0.signIn == local.value } }?.key
            )
        }
        // Without "Show in Usage", T3 Code doesn't say which organization it is. The email has to do then, as long
        // as it can only mean one account.
        for (index, agents) in agentsByAccount.enumerated() where accounts[index].localAccountKey == nil {
            let agentSignIns = agents.compactMap(\.signIn)
            guard let signIn = agentSignIns.first, agentSignIns.allSatisfy({ $0.organizationId == nil }) else { continue }
            let candidates = signIns.filter { $0.value.email == signIn.email }
            guard candidates.count == 1, !accounts.contains(where: { $0.localAccountKey == candidates[0].key }) else { continue }
            accounts[index].localAccountKey = candidates[0].key
        }
        return accounts
    }
}

private nonisolated extension T3RemoteAgent {
    /// Two agents can use one folder, or two folders one account.
    func sharesAccount(with other: T3RemoteAgent) -> Bool {
        if let folder, folder == other.folder { return true }
        return signIn?.organizationId != nil && signIn == other.signIn
    }
}
