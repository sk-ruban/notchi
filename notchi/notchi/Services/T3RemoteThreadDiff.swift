import Foundation

/// A thread notchi follows on another Mac.
nonisolated struct T3RemoteTrackedThread: Equatable, Sendable {
    let thread: T3RemoteThread
    let activity: T3RemoteActivity
    /// The thread it's shown under as a subagent; nil when it has its own sprite.
    let parentId: String?
}

nonisolated enum T3RemoteChange: Equatable, Sendable {
    case working(T3RemoteThread)
    /// Went from one run straight into the next, as with a queued message.
    case startedAnotherRun(T3RemoteThread)
    /// Carries on with the run that was waiting for the user.
    case resumed(T3RemoteThread)
    case waitingForUser(T3RemoteThread)
    case finished(T3RemoteThread)
    case ended(T3RemoteThread)
}

nonisolated enum T3RemoteThreadDiff {
    /// The threads that get a sprite, and the busy subagents under them. A subagent counts toward its
    /// topmost listed ancestor, which waits for the user when one of its subagents does.
    static func trackedThreads(in threads: [String: T3RemoteThread], at now: Date) -> [String: T3RemoteTrackedThread] {
        var tracked: [String: T3RemoteTrackedThread] = [:]
        for (id, thread) in threads where thread.isListed && thread.provider != nil {
            tracked[id] = thread.activity(at: now).map { T3RemoteTrackedThread(thread: thread, activity: $0, parentId: nil) }
        }

        for subagent in threads.values where subagent.isSubagent {
            let ancestors = ancestors(of: subagent, in: threads)
            guard let parentId = ancestors.last?.id,
                  let parent = tracked[parentId],
                  let activity = subagent.activity(at: now, needsUser: subagent.needsUser(below: ancestors)),
                  activity != .finished else { continue }
            tracked[subagent.id] = T3RemoteTrackedThread(thread: subagent, activity: activity, parentId: parentId)
            if activity == .waitingForUser {
                tracked[parentId] = T3RemoteTrackedThread(thread: parent.thread, activity: .waitingForUser, parentId: nil)
            }
        }
        return tracked
    }

    /// What changed among the threads with a sprite of their own.
    static func changes(
        from old: [String: T3RemoteTrackedThread],
        to new: [String: T3RemoteTrackedThread]
    ) -> [T3RemoteChange] {
        var changes: [T3RemoteChange] = []

        for (id, before) in old.sorted(by: { $0.key < $1.key }) where before.parentId == nil {
            if new[id].map({ !isSameSession($0, before) }) ?? true {
                changes.append(.ended(before.thread))
            }
        }

        for (id, after) in new.sorted(by: { $0.key < $1.key }) where after.parentId == nil {
            let before = old[id].flatMap { isSameSession($0, after) ? $0 : nil }
            let isSameRun = before?.thread.activeRunId == after.thread.activeRunId
            switch (before?.activity, after.activity) {
            case (.working, .working):
                if !isSameRun, after.thread.activeRunId != nil {
                    changes.append(.startedAnotherRun(after.thread))
                }
            case (.waitingForUser, .working) where isSameRun:
                changes.append(.resumed(after.thread))
            case (_, .working):
                changes.append(.working(after.thread))
            // A thread notchi never saw working didn't just finish.
            case (.waitingForUser, .waitingForUser), (.finished, .finished), (nil, .finished):
                break
            case (_, .waitingForUser):
                changes.append(.waitingForUser(after.thread))
            case (_, .finished):
                changes.append(.finished(after.thread))
            }
        }
        return changes
    }

    /// T3 Code can hand a thread to another agent, which gives it another mascot.
    private static func isSameSession(_ lhs: T3RemoteTrackedThread, _ rhs: T3RemoteTrackedThread) -> Bool {
        lhs.parentId == nil && rhs.parentId == nil && lhs.thread.provider == rhs.thread.provider
    }

    /// The threads above a subagent, from the one that started it up to the first that T3 Code lists; empty without one.
    private static func ancestors(of subagent: T3RemoteThread, in threads: [String: T3RemoteThread]) -> [T3RemoteThread] {
        var ancestors: [T3RemoteThread] = []
        var visited: Set<String> = [subagent.id]
        while let parentId = (ancestors.last ?? subagent).lineage?.parentThreadId,
              let parent = threads[parentId],
              visited.insert(parentId).inserted {
            ancestors.append(parent)
            if parent.isListed { return ancestors }
        }
        return []
    }
}
