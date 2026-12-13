import Foundation

/// A T3 Code delegate: a child thread one chat started, which runs as an agent session of its own.
nonisolated struct T3Delegation: Equatable, Sendable {
    /// The thread of the chat that started the delegate.
    let parentThreadId: String
    /// What the parent was called, shown while T3 Code has it stopped waiting for its delegates.
    let parentName: String
    /// The title the parent gave the delegate.
    let title: String?
}

extension T3Delegation {
    /// Delegates whose chat is among `sessions`, by that chat's session id. A delegate's own delegates
    /// count toward the chat at the top, the only one of them with a full-size sprite to stand beside.
    static func delegatesByParentSession(
        sessions: [SessionData],
        delegations: [String: T3Delegation]
    ) -> [String: [SessionData]] {
        var sessionsByThread: [String: SessionData] = [:]
        for session in sessions {
            if let threadId = session.t3ThreadId, sessionsByThread[threadId] == nil {
                sessionsByThread[threadId] = session
            }
        }

        func topParent(of session: SessionData) -> SessionData? {
            var visitedThreadIds: Set<String> = []
            var current = session
            while let threadId = current.t3ThreadId,
                  let parentThreadId = delegations[threadId]?.parentThreadId,
                  let parent = sessionsByThread[parentThreadId] {
                // Threads that name each other as parent have no top.
                guard visitedThreadIds.insert(threadId).inserted else { return nil }
                current = parent
            }
            return current === session ? nil : current
        }

        var delegatesByParent: [String: [SessionData]] = [:]
        for session in sessions.sorted(by: { $0.id < $1.id }) {
            if let parent = topParent(of: session) {
                delegatesByParent[parent.id, default: []].append(session)
            }
        }
        return delegatesByParent
    }

    /// Whether a turn ending in `session` hands the user a result: not a delegate reporting back to its
    /// chat, and not a chat that stopped to wait for delegates still at work.
    static func stopIsFinalResult(
        of session: SessionData,
        sessions: [SessionData],
        delegations: [String: T3Delegation]
    ) -> Bool {
        // The thread id marks a delegate before its parent is known.
        if session.t3ThreadId?.hasPrefix(T3ThreadLineageReader.delegatedThreadPrefix) == true {
            return false
        }
        guard let chatThreadId = session.t3ThreadId else { return true }

        // Follows the recorded links, not the sessions, so a dismissed delegate does not hide its own delegates.
        func descendsFromChat(_ threadId: String) -> Bool {
            var visitedThreadIds: Set<String> = []
            var current = threadId
            while let parentThreadId = delegations[current]?.parentThreadId {
                if parentThreadId == chatThreadId { return true }
                guard visitedThreadIds.insert(current).inserted else { return false }
                current = parentThreadId
            }
            return false
        }

        return !sessions.contains { other in
            // A delegate waiting on the user has not finished either.
            let isUnfinished = other.task == .working || other.task == .compacting || other.task == .waiting
            return isUnfinished && other.t3ThreadId.map(descendsFromChat) == true
        }
    }
}

/// A row of the session list: a session, or the stand-in for a chat that is waiting on its delegates.
enum SessionListEntry: Identifiable {
    case session(SessionData, isDelegate: Bool)
    case waitingParent(threadId: String, name: String)

    var id: String {
        switch self {
        case .session(let session, _): session.id
        case .waitingParent(let threadId, _): "t3-waiting-parent:\(threadId)"
        }
    }

    /// `sessions` in their given order, with each T3 Code delegate moved under the chat that started it.
    static func entries(sessions: [SessionData], delegations: [String: T3Delegation]) -> [SessionListEntry] {
        func delegation(of session: SessionData) -> T3Delegation? {
            session.t3ThreadId.flatMap { delegations[$0] }
        }

        var trackedThreadIds: Set<String> = []
        var delegatesByParentThread: [String: [SessionData]] = [:]
        for session in sessions {
            if let threadId = session.t3ThreadId {
                trackedThreadIds.insert(threadId)
            }
            if let parentThreadId = delegation(of: session)?.parentThreadId {
                delegatesByParentThread[parentThreadId, default: []].append(session)
            }
        }

        var entries: [SessionListEntry] = []
        var listedSessionIds: Set<String> = []
        var listedWaitingParents: Set<String> = []

        func list(_ session: SessionData, isDelegate: Bool) {
            guard listedSessionIds.insert(session.id).inserted else { return }
            entries.append(.session(session, isDelegate: isDelegate))
            for delegate in session.t3ThreadId.flatMap({ delegatesByParentThread[$0] }) ?? [] {
                list(delegate, isDelegate: true)
            }
        }

        for session in sessions {
            guard let delegation = delegation(of: session) else {
                list(session, isDelegate: false)
                continue
            }
            // Listed under its parent, wherever that sits in the order.
            if trackedThreadIds.contains(delegation.parentThreadId) { continue }
            if listedWaitingParents.insert(delegation.parentThreadId).inserted {
                entries.append(.waitingParent(threadId: delegation.parentThreadId, name: delegation.parentName))
                for delegate in delegatesByParentThread[delegation.parentThreadId] ?? [] {
                    list(delegate, isDelegate: true)
                }
            }
        }
        // Threads that name each other as parent would otherwise never be listed.
        for session in sessions {
            list(session, isDelegate: false)
        }
        return entries
    }
}
