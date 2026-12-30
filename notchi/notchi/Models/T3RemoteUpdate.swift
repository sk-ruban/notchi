import Foundation

/// A change T3 Code reports over its live feed.
nonisolated enum T3RemoteUpdate: Equatable, Sendable {
    /// Every thread; one that's missing is gone.
    case list([T3RemoteThread])
    case thread(T3RemoteThread)
    case threadRemoved(id: String)
    /// The recent part of a followed thread's timeline, sent once at the start.
    case timeline(threadId: String, items: [T3RemoteItem])
    case item(T3RemoteItem)
    /// Took back a followed thread's newest runs, messages and all.
    case rolledBack(threadId: String)
    /// Every agent T3 Code has set up; sent once at the start and again when one changes, as its limits do.
    case agents([T3RemoteAgent])
    /// The answer to asking what the agents spent.
    case spend(T3RemoteSpend)
    /// A kind notchi has no use for, or that T3 Code added since.
    case other
}

nonisolated extension T3RemoteUpdate: Decodable {
    private static let activeLocation = "active"
    private static let itemUpdated = "turn-item.updated"
    private static let runUpdated = "run.updated"
    private static let rolledBackStatus = "rolled_back"

    private enum CodingKeys: String, CodingKey {
        case kind, snapshot, projection, thread, threadId, location, event, config, payload
        case resolvedRoots = "resolvedRepositoryIdentityRoots"
    }

    private struct List: Decodable {
        let threads: [Attempt<T3RemoteThread>]
    }

    private struct Timeline: Decodable {
        struct Thread: Decodable {
            let id: String
        }

        struct Entry: Decodable {
            let item: T3RemoteItem
        }

        let thread: Thread
        let visibleTurnItems: [Attempt<Entry>]
    }

    private struct Event: Decodable {
        let type: String
        let threadId: String?
    }

    private struct ItemEvent: Decodable {
        let payload: Attempt<T3RemoteItem>
    }

    private struct RunEvent: Decodable {
        struct Run: Decodable {
            let status: String
        }

        let payload: Run
    }

    private struct AgentList: Decodable {
        let providers: [Attempt<T3RemoteAgent>]
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.kind) else {
            // The feed of T3 Code's own state. It starts with all of it, then sends what changed.
            let list = try container.decode(AgentList.self, forKey: container.contains(.config) ? .config : .payload)
            self = .agents(list.providers.compactMap(\.value))
            return
        }
        switch try container.decode(String.self, forKey: .kind) {
        case "snapshot" where container.contains(.projection):
            let timeline = try container.decode(Timeline.self, forKey: .projection)
            self = .timeline(threadId: timeline.thread.id, items: timeline.visibleTurnItems.compactMap(\.value?.item))
        case "snapshot":
            let list = try container.decode(List.self, forKey: .snapshot)
            // T3 Code follows the list with one that only adds detail to projects and leaves the threads out.
            if container.contains(.resolvedRoots), list.threads.isEmpty {
                self = .other
            } else {
                self = .list(list.threads.compactMap(\.value))
            }
        case "thread.updated":
            self = .thread(try container.decode(T3RemoteThread.self, forKey: .thread))
        case "thread.removed" where try container.decode(String.self, forKey: .location) == Self.activeLocation:
            self = .threadRemoved(id: try container.decode(String.self, forKey: .threadId))
        case "event":
            let event = try container.decode(Event.self, forKey: .event)
            switch event.type {
            case Self.itemUpdated:
                self = try container.decode(ItemEvent.self, forKey: .event).payload.value.map(T3RemoteUpdate.item) ?? .other
            case Self.runUpdated:
                let run = try container.decode(RunEvent.self, forKey: .event).payload
                self = event.threadId.flatMap { run.status == Self.rolledBackStatus ? .rolledBack(threadId: $0) : nil } ?? .other
            default:
                self = .other
            }
        default:
            self = .other
        }
    }
}

/// One message of the live feed's request protocol, which wraps the updates.
nonisolated struct T3RemoteMessage: Equatable, Sendable {
    nonisolated enum Kind: String, Sendable {
        case chunk = "Chunk"
        /// The request is over, with its answer if it had one; following something only ends when it can't go on.
        case exit = "Exit"
        /// T3 Code couldn't make sense of what notchi sent.
        case defect = "Defect"
        case pong = "Pong"
    }

    /// nil for a kind notchi doesn't know.
    let kind: Kind?
    let requestId: String?
    let updates: [T3RemoteUpdate]

    static func messages(in text: String) throws -> [T3RemoteMessage] {
        let data = Data(text.utf8)
        let decoder = JSONDecoder()
        return if text.hasPrefix("[") {
            try decoder.decode([T3RemoteMessage].self, from: data)
        } else {
            [try decoder.decode(T3RemoteMessage.self, from: data)]
        }
    }
}

nonisolated extension T3RemoteMessage: Decodable {
    private enum CodingKeys: String, CodingKey {
        case tag = "_tag"
        case requestId, values, exit
    }

    private struct Exit: Decodable {
        let value: T3RemoteSpend
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = Kind(rawValue: try container.decode(String.self, forKey: .tag))
        requestId = try container.decodeIfPresent(String.self, forKey: .requestId)
        updates = switch kind {
        case .chunk: try container.decode([Attempt<T3RemoteUpdate>].self, forKey: .values).compactMap(\.value)
        // Of the calls that answer once, notchi only reads the answer about spend.
        case .exit: (try? container.decode(Exit.self, forKey: .exit)).map { [.spend($0.value)] } ?? []
        case .defect, .pong, nil: []
        }
    }
}

/// nil in place of an element that doesn't decode, so one thread in a shape notchi doesn't know can't hide the rest.
nonisolated struct Attempt<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
