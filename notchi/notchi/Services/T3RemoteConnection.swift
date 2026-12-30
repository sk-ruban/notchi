import Foundation

/// A live connection's raw text messages.
nonisolated protocol T3RemoteSocket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    /// Makes a `receive` that is still waiting throw.
    func close()
}

nonisolated struct T3RemoteWebSocket: T3RemoteSocket {
    let task: URLSessionWebSocketTask

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw T3RemoteError.unexpectedResponse
        }
    }

    func close() {
        task.cancel(with: .goingAway, reason: nil)
    }
}

/// One live connection to T3 Code: asks to follow the thread list, some timelines and the agents' limits, and hands
/// back what changed.
@MainActor
final class T3RemoteConnection {
    private static let followThreadsCall = "orchestration.subscribeShell"
    private static let followTimelineCall = "orchestration.subscribeThread"
    private static let followAgentsCall = "subscribeServerConfig"
    private static let refreshAgentsCall = "server.refreshProviders"
    private static let spendCall = "server.getUsageSummary"

    let canReadSpend: Bool
    private let socket: any T3RemoteSocket
    private var requestCount = 0
    private var threadListRequestId: String?
    private var timelineRequestIds: [String: String] = [:]
    /// Threads whose timeline T3 Code stopped sending, left alone until the next `retryEndedTimelines`.
    private var endedTimelines: Set<String> = []
    private(set) var lastHeardAt = ContinuousClock.now

    private struct Request<Options: Encodable>: Encodable {
        let _tag = "Request"
        let id: String
        let tag: String
        let payload: Options
        let headers: [String] = []
    }

    private struct Control: Encodable {
        let _tag: String
        var requestId: String?
    }

    private struct ThreadListOptions: Encodable {
        let omitIdleSubagents = true
        let omitOlderSettled = true
    }

    /// Asks for the newest part of the timeline, with the bodies notchi doesn't show left out.
    private struct TimelineOptions: Encodable {
        let threadId: String
        let acceptBoundedSnapshot = true
        let acceptHistoryGap = true
        let acceptDeferredWork = true
        let acceptDeferredTurns = true
        let acceptCompactTurnItems = true
        let acceptCompactItemBodies = true
        let acceptPrunedOffWindowMessages = true
    }

    /// Leaves out what only T3 Code's own screens need. The agents come with the rest of its state.
    private struct AgentListOptions: Encodable {
        let omitKeybindings = true
        let workspaceSnapshotsOnDemand = true
        let providerCatalogsOnDemand = true
        let providerCatalogDigests = true
        let providerStatusDeltas = true
    }

    private struct AgentRefreshOptions: Encodable {
        let limitsOnly = true
        let omitProviders = true
    }

    private struct SpendOptions: Encodable {
        let sinceDay: String
        let untilDay: String
        let timeZone: String
        /// Another app may have had it counted a moment ago.
        let maxStaleMs = 60_000
    }

    init(socket: any T3RemoteSocket, canReadSpend: Bool) {
        self.socket = socket
        self.canReadSpend = canReadSpend
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    func followThreadList() async throws {
        let id = nextRequestId()
        threadListRequestId = id
        try await send(Request(id: id, tag: Self.followThreadsCall, payload: ThreadListOptions()))
    }

    func followAgents() async throws {
        try await send(Request(id: nextRequestId(), tag: Self.followAgentsCall, payload: AgentListOptions()))
    }

    /// Has T3 Code read the agents' limits again. The followed list brings them.
    func refreshLimits() async throws {
        try await send(Request(id: nextRequestId(), tag: Self.refreshAgentsCall, payload: AgentRefreshOptions()))
    }

    /// Asks what the agents spent from the first day through the last, with days written as 2026-12-29.
    func askForSpend(from firstDay: String, through lastDay: String, timeZone: String) async throws {
        let options = SpendOptions(sinceDay: firstDay, untilDay: lastDay, timeZone: timeZone)
        try await send(Request(id: nextRequestId(), tag: Self.spendCall, payload: options))
    }

    /// Follows exactly these threads' timelines, leaving any others it followed before.
    func followTimelines(of threadIds: Set<String>) async throws {
        endedTimelines.formIntersection(threadIds)
        let left = timelineRequestIds.filter { !threadIds.contains($0.key) }
        let new = threadIds.subtracting(timelineRequestIds.keys).subtracting(endedTimelines).sorted().map { ($0, nextRequestId()) }
        left.keys.forEach { timelineRequestIds[$0] = nil }
        new.forEach { timelineRequestIds[$0] = $1 }

        for requestId in left.values {
            try await send(Control(_tag: "Interrupt", requestId: requestId))
        }
        for (threadId, requestId) in new {
            try await send(Request(id: requestId, tag: Self.followTimelineCall, payload: TimelineOptions(threadId: threadId)))
        }
    }

    func retryEndedTimelines() {
        endedTimelines = []
    }

    /// Waits for the next message; throws once the connection is over or the thread list can't be followed.
    func nextUpdates() async throws -> [T3RemoteUpdate] {
        let text = try await socket.receive()
        lastHeardAt = .now
        var updates: [T3RemoteUpdate] = []
        for message in try await Self.messages(in: text) {
            switch message.kind {
            case .chunk:
                updates += message.updates
                // T3 Code holds back a request's next chunk until this one is acknowledged.
                try await send(Control(_tag: "Ack", requestId: message.requestId))
            case .exit where message.requestId == threadListRequestId, .defect:
                throw T3RemoteError.unexpectedResponse
            case .exit:
                updates += message.updates
                // Ending one that notchi left itself matches nothing here, nor does a call that only answers once.
                if let threadId = timelineRequestIds.first(where: { $0.value == message.requestId })?.key {
                    timelineRequestIds[threadId] = nil
                    endedTimelines.insert(threadId)
                }
            case .pong, nil:
                break
            }
        }
        for case .rolledBack(let threadId) in updates {
            // Following it anew brings a timeline without what was taken back.
            if let requestId = timelineRequestIds.removeValue(forKey: threadId) {
                try await send(Control(_tag: "Interrupt", requestId: requestId))
            }
        }
        return updates
    }

    /// T3 Code answers, which moves `lastHeardAt` even while no thread changes.
    func ping() async throws {
        try await send(Control(_tag: "Ping"))
    }

    // @concurrent keeps decoding a long thread list off the main actor.
    @concurrent
    private nonisolated static func messages(in text: String) async throws -> [T3RemoteMessage] {
        try T3RemoteMessage.messages(in: text)
    }

    private func nextRequestId() -> String {
        requestCount += 1
        return String(requestCount)
    }

    private func send(_ message: some Encodable) async throws {
        try await socket.send(String(decoding: JSONEncoder().encode(message), as: UTF8.self))
    }
}
