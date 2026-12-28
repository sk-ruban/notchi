import Foundation

/// Who a Devin token belongs to (`GET /v3/self`).
nonisolated struct DevinCloudIdentity: Decodable, Equatable, Sendable {
    /// nil for a service user's key, which then lists its whole organization.
    var userId: String?
    var orgId: String?
    var sessionsOrgId: String?

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case orgId = "org_id"
        case sessionsOrgId = "devin_sessions_org_id"
    }

    var organizationId: String? {
        sessionsOrgId ?? orgId
    }
}

/// What one read of a session's messages returned.
nonisolated struct DevinCloudMessagesRead: Equatable, Sendable {
    let messages: [DevinCloudMessage]
    /// Reading again from here returns the last page read plus whatever was added since.
    let resumeCursor: String?
    /// false when the page limit stopped the read before the newest message.
    let reachedEnd: Bool
}

nonisolated enum DevinCloudAPIError: Error, Equatable {
    case tokenRejected
    case rateLimited
    case unexpectedStatus(Int)
    case invalidResponse
    /// More sessions than the page limit allows; a partial list would make the rest look ended.
    case incompleteList
}

nonisolated struct DevinCloudAPI: Sendable {
    static let baseURL = URL(string: "https://api.devin.ai/v3")!
    static let pageSize = 200
    // A day of one user's sessions fits in a page or two; the cap bounds a runaway cursor.
    static let maxPages = 5
    private static let requestTimeout: TimeInterval = 20
    private static let rejectedTokenStatuses: Set<Int> = [401, 403]
    private static let rateLimitedStatus = 429
    private static let successStatuses = 200..<300

    // Ephemeral: nothing Devin returns is cached or written to disk.
    private static let urlSession = URLSession(configuration: .ephemeral)

    var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
        try await DevinCloudAPI.urlSession.data(for: request)
    }

    private struct Page<Item: Decodable>: Decodable {
        let items: [Item]
        let hasNextPage: Bool?
        let endCursor: String?

        enum CodingKeys: String, CodingKey {
            case items
            case hasNextPage = "has_next_page"
            case endCursor = "end_cursor"
        }
    }

    func identity(token: String) async throws -> DevinCloudIdentity {
        try await get(Self.request(path: "self", token: token))
    }

    /// The token owner's sessions updated since `updatedAfter`, archived ones included: they no longer
    /// show as live, but what they spent still counts.
    func sessions(token: String, identity: DevinCloudIdentity, updatedAfter: Date) async throws -> [DevinCloudSession] {
        var sessions: [DevinCloudSession] = []
        var cursor: String?
        for _ in 0..<Self.maxPages {
            let page: Page<DevinCloudSession> = try await get(Self.sessionsRequest(
                token: token,
                identity: identity,
                updatedAfter: updatedAfter,
                cursor: cursor
            ))
            sessions += page.items
            guard page.hasNextPage == true, let endCursor = page.endCursor else { return sessions }
            cursor = endCursor
        }
        throw DevinCloudAPIError.incompleteList
    }

    /// Devin lists messages oldest first with no way to start from the end, so the first read of a
    /// session walks every page; later reads pass the cursor back and get only its last page.
    func messages(
        token: String,
        identity: DevinCloudIdentity,
        sessionId: String,
        after startCursor: String?
    ) async throws -> DevinCloudMessagesRead {
        guard let organizationId = identity.organizationId else { throw DevinCloudAPIError.invalidResponse }
        var messages: [DevinCloudMessage] = []
        var cursor = startCursor
        for _ in 0..<Self.maxPages {
            var query = [URLQueryItem(name: "first", value: String(Self.pageSize))]
            if let cursor {
                query.append(URLQueryItem(name: "after", value: cursor))
            }
            let page: Page<DevinCloudMessage> = try await get(Self.request(
                path: "organizations/\(organizationId)/sessions/\(sessionId)/messages",
                query: query,
                token: token
            ))
            messages += page.items
            guard page.hasNextPage == true, let endCursor = page.endCursor else {
                return DevinCloudMessagesRead(messages: messages, resumeCursor: cursor, reachedEnd: true)
            }
            cursor = endCursor
        }
        return DevinCloudMessagesRead(messages: messages, resumeCursor: cursor, reachedEnd: false)
    }

    static func sessionsRequest(
        token: String,
        identity: DevinCloudIdentity,
        updatedAfter: Date,
        cursor: String?
    ) throws -> URLRequest {
        guard let organizationId = identity.organizationId else { throw DevinCloudAPIError.invalidResponse }
        var query = [
            URLQueryItem(name: "first", value: String(pageSize)),
            URLQueryItem(name: "updated_after", value: String(Int(updatedAfter.timeIntervalSince1970))),
        ]
        if let userId = identity.userId {
            query.append(URLQueryItem(name: "user_ids", value: userId))
        }
        if let cursor {
            query.append(URLQueryItem(name: "after", value: cursor))
        }
        return request(path: "organizations/\(organizationId)/sessions", query: query, token: token)
    }

    private static func request(path: String, query: [URLQueryItem] = [], token: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path).appending(queryItems: query))
        request.timeoutInterval = requestTimeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func get<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        let (data, response) = try await fetch(request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw DevinCloudAPIError.invalidResponse
        }
        if Self.rejectedTokenStatuses.contains(status) {
            throw DevinCloudAPIError.tokenRejected
        }
        if status == Self.rateLimitedStatus {
            throw DevinCloudAPIError.rateLimited
        }
        guard Self.successStatuses.contains(status) else {
            throw DevinCloudAPIError.unexpectedStatus(status)
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw DevinCloudAPIError.invalidResponse
        }
        return decoded
    }
}
