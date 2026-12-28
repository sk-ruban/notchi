import Foundation

/// A live cloud session notchi is following.
nonisolated struct DevinCloudTrackedSession: Equatable, Sendable {
    let session: DevinCloudSession
    let activity: DevinCloudActivity
    /// The session it's shown under as a subagent; nil when it has its own sprite.
    let parentId: String?
}

nonisolated enum DevinCloudChange: Equatable, Sendable {
    case working(DevinCloudSession)
    case waitingForUser(DevinCloudSession)
    case ended(sessionId: String)
    case subagentStarted(DevinCloudSession, parent: DevinCloudSession)
    case subagentStopped(subagentId: String, parent: DevinCloudSession)
}

nonisolated enum DevinCloudSessionDiff {
    /// What changed between the sessions notchi follows and Devin's latest list. A child session
    /// counts as a subagent of its topmost live ancestor, and only while it is working.
    static func changes(
        from tracked: [String: DevinCloudTrackedSession],
        to sessions: [DevinCloudSession],
        isFirstPoll: Bool
    ) -> (changes: [DevinCloudChange], tracked: [String: DevinCloudTrackedSession]) {
        let next = trackedSessions(in: sessions)
        var changes: [DevinCloudChange] = []

        for (id, old) in tracked.sorted(by: { $0.key < $1.key }) {
            if let new = next[id], new.parentId == old.parentId { continue }
            guard let parentId = old.parentId else {
                changes.append(.ended(sessionId: id))
                continue
            }
            // A parent that ended takes its subagents with it.
            if let parent = next[parentId], parent.parentId == nil {
                changes.append(.subagentStopped(subagentId: id, parent: parent.session))
            }
        }

        let sortedNext = next.sorted { $0.key < $1.key }
        for (id, new) in sortedNext where new.parentId == nil {
            let old = tracked[id].flatMap { $0.parentId == nil ? $0 : nil }
            guard old?.activity != new.activity else { continue }
            switch new.activity {
            case .working:
                changes.append(.working(new.session))
            case .waitingForUser:
                // A session already waiting when notchi first looks didn't just finish.
                if old != nil || !isFirstPoll {
                    changes.append(.waitingForUser(new.session))
                }
            }
        }

        for (id, new) in sortedNext {
            guard let parentId = new.parentId, tracked[id]?.parentId != parentId, let parent = next[parentId] else { continue }
            changes.append(.subagentStarted(new.session, parent: parent.session))
        }

        return (changes, next)
    }

    private static func trackedSessions(in sessions: [DevinCloudSession]) -> [String: DevinCloudTrackedSession] {
        var liveSessions: [String: DevinCloudSession] = [:]
        for session in sessions where session.activity != nil {
            liveSessions[session.id] = session
        }

        var tracked: [String: DevinCloudTrackedSession] = [:]
        for (id, session) in liveSessions {
            guard let activity = session.activity else { continue }
            let ancestorId = topmostLiveAncestorId(of: session, in: liveSessions)
            if ancestorId == id {
                tracked[id] = DevinCloudTrackedSession(session: session, activity: activity, parentId: nil)
            } else if activity == .working {
                tracked[id] = DevinCloudTrackedSession(session: session, activity: activity, parentId: ancestorId)
            }
        }
        // Sessions that name each other as parent have no top; none of them is shown.
        return tracked.filter { _, entry in
            entry.parentId.map { tracked[$0]?.parentId == .some(nil) } ?? true
        }
    }

    private static func topmostLiveAncestorId(of session: DevinCloudSession, in liveSessions: [String: DevinCloudSession]) -> String {
        var current = session
        var visited: Set<String> = [session.id]
        while let parentId = current.parentSessionId,
              let parent = liveSessions[parentId],
              visited.insert(parentId).inserted {
            current = parent
        }
        return current.id
    }
}
