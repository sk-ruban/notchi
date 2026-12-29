import Foundation

/// One entry of a thread's timeline: a message, a question, a tool call. Kinds notchi doesn't show decode too.
nonisolated struct T3RemoteItem: Decodable, Equatable, Sendable {
    nonisolated struct Question: Decodable, Equatable, Sendable {
        nonisolated struct Option: Decodable, Equatable, Sendable {
            let label: String
            var description: String?
        }

        let question: String
        var header: String?
        var options: [Option]?
    }

    static let approvalRequest = "approval_request"
    static let secretRequest = "secret_request"

    let id: String
    let threadId: String
    let type: String
    /// Grows through the thread, across its runs.
    let ordinal: Int
    var status: String?
    var startedAt: String?
    var text: String?
    var streaming: Bool?
    /// What an approval is for, such as the command to run.
    var prompt: String?
    var reason: String?
    /// The password or token a card asks for.
    var label: String?
    var questions: [Question]?
}

/// A thread's newest exchange: the last message sent to its agent, what the agent said since, and
/// what it is asking now.
nonisolated struct T3RemoteConversation: Equatable, Sendable {
    private static let userMessage = "user_message"
    private static let assistantMessage = "assistant_message"
    private static let requests: Set<String> = [
        "user_input_request", T3RemoteItem.approvalRequest, T3RemoteItem.secretRequest, "link_request",
    ]
    private static let waitingStatus = "waiting"

    let threadId: String
    private(set) var prompt: T3RemoteItem?
    private(set) var replies: [T3RemoteItem] = []
    private(set) var openRequests: [T3RemoteItem] = []

    init(threadId: String) {
        self.threadId = threadId
    }

    /// Starts over from the newest part of the timeline, which leaves out what was rolled back or answered.
    /// In a long turn it starts after the prompt, so that and the replies before it are kept.
    mutating func catchUp(on items: [T3RemoteItem]) {
        let own = items.filter { $0.threadId == threadId }
        let known = self
        self = T3RemoteConversation(threadId: threadId)
        if let start = own.map(\.ordinal).min(), !own.contains(where: { $0.type == Self.userMessage }),
           let knownPrompt = known.prompt, knownPrompt.ordinal < start {
            prompt = knownPrompt
            replies = known.replies.filter { $0.ordinal < start }
        }
        own.forEach { apply($0) }
    }

    mutating func apply(_ item: T3RemoteItem) {
        // A fork starts with its source thread's items, whose ordinals count separately.
        guard item.threadId == threadId, item.ordinal >= (prompt?.ordinal ?? .min) else { return }
        switch item.type {
        case Self.userMessage:
            prompt = item
            replies.removeAll { $0.ordinal < item.ordinal }
        case Self.assistantMessage:
            guard item.streaming != true, item.text?.isEmpty == false else { return }
            Self.put(item, in: &replies)
            replies.removeFirst(max(0, replies.count - SessionData.maxAssistantMessages))
        case _ where Self.requests.contains(item.type):
            openRequests.removeAll { $0.id == item.id }
            if item.status == Self.waitingStatus {
                Self.put(item, in: &openRequests)
            }
        default:
            break
        }
    }

    private static func put(_ item: T3RemoteItem, in items: inout [T3RemoteItem]) {
        items.removeAll { $0.id == item.id }
        items.insert(item, at: items.firstIndex { $0.ordinal > item.ordinal } ?? items.endIndex)
    }
}

extension PendingQuestion {
    /// Something the user can only settle in T3 Code, so it has no choices to show.
    static func inT3Code(_ text: String?, header: String? = nil) -> PendingQuestion {
        let waiting = String(localized: "Waiting for you")
        guard let text, !text.isEmpty else { return PendingQuestion(question: waiting, header: header, options: []) }
        return PendingQuestion(question: text, header: header ?? waiting, options: [])
    }
}

extension T3RemoteItem {
    var pendingQuestions: [PendingQuestion] {
        if let questions {
            return questions.map { question in
                PendingQuestion(
                    question: question.question,
                    header: question.header,
                    options: (question.options ?? []).map { ($0.label, $0.description) }
                )
            }
        }
        return switch type {
        case Self.approvalRequest: [.inT3Code(prompt ?? reason, header: String(localized: "Permission Request"))]
        case Self.secretRequest: [.inT3Code(reason, header: label)]
        default: [.inT3Code(reason)]
        }
    }
}
