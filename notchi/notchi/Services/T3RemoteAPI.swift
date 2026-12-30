import Foundation

/// How T3 Code introduces itself, to anyone who asks.
nonisolated struct T3RemoteEnvironment: Decodable, Equatable, Sendable {
    nonisolated struct Capabilities: Decodable, Equatable, Sendable {
        var accessTokenRenewal: Bool?
    }

    let environmentId: String
    /// The machine's name.
    let label: String
    var orchestrationProtocolVersion: Int?
    var capabilities: Capabilities?
}

/// A sign-in to T3 Code on another Mac, kept in the Keychain.
nonisolated struct T3RemotePairing: Codable, Equatable, Sendable {
    let address: URL
    let environmentId: String
    let machineName: String
    let deviceKey: Data
    /// The token pairing gave. It expires within the hour, but T3 Code trades it for a fresh one for as
    /// long as the sign-in lasts, so the Keychain is only written once.
    let token: String
}

/// What opens the live feed, for the next hour.
nonisolated struct T3RemoteToken: Decodable, Equatable, Sendable {
    fileprivate static let readThreadsScope = "orchestration:read"
    fileprivate static let readSpendScope = "diagnostics:read"

    let value: String
    private let scope: String?

    private enum CodingKeys: String, CodingKey {
        case value = "access_token"
        case scope
    }

    /// Not allowed by a sign-in from before notchi asked for it, or by a code that leaves it out.
    var canReadSpend: Bool {
        scope?.split(separator: " ").contains { $0 == Self.readSpendScope } == true
    }
}

/// The few calls notchi makes to T3 Code before it can listen to the live feed. It only ever asks to read.
nonisolated struct T3RemoteAPI: Sendable {
    static let protocolVersion = 2
    private static let scopes = [T3RemoteToken.readThreadsScope, T3RemoteToken.readSpendScope]
    private static let clientName = "Notchi"
    /// Run on the other Mac, prints a code that allows only what notchi asks for. The T3 Code app puts `t3` there.
    /// From the home folder, because inside a worktree `t3` only looks for that worktree's own server.
    static let pairingCommand = "cd ~ && ~/.t3/bin/t3 pair --label \(clientName) --ttl 15m \(scopes.map { "--scope \($0)" }.joined(separator: " ")) | grep Token"
    private static let tokenExchangeGrant = "urn:ietf:params:oauth:grant-type:token-exchange"
    private static let accessTokenType = "urn:ietf:params:oauth:token-type:access_token"
    private static let pairingCodeType = "urn:t3:params:oauth:token-type:environment-bootstrap"
    private static let requestTimeout: TimeInterval = 10
    private static let rejectedStatuses: Set<Int> = [401, 403]
    private static let successStatuses = 200..<300
    // A long thread list arrives as one message, far over URLSession's default limit of 1 MB.
    private static let maximumMessageSize = 64 * 1_024 * 1_024

    // Ephemeral: nothing T3 Code returns is cached or written to disk.
    private static let urlSession = URLSession(configuration: .ephemeral, delegate: RedirectRefuser(), delegateQueue: nil)

    var fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
        try await T3RemoteAPI.urlSession.data(for: request)
    }
    var lookUp: @Sendable (String) async -> [String] = { name in await T3RemoteAddress.lookUp(name) }
    var openSocket: @Sendable (URLRequest) -> any T3RemoteSocket = { request in
        let task = T3RemoteAPI.urlSession.webSocketTask(with: request)
        task.maximumMessageSize = T3RemoteAPI.maximumMessageSize
        task.resume()
        return T3RemoteWebSocket(task: task)
    }

    private struct TicketResponse: Decodable {
        let ticket: String
    }

    private struct Refusal: Decodable {
        /// Set when T3 Code couldn't use the proof, as when the two Macs' clocks are minutes apart.
        let dpopFailureReason: String?
    }

    /// Where to send requests for a saved address; the calls below take what this returns.
    func resolve(_ address: URL) async throws -> URL {
        try await T3RemoteAddress.resolve(address, lookUp: lookUp)
    }

    func environment(at address: URL) async throws -> T3RemoteEnvironment {
        try await send(request("GET", address.appending(path: ".well-known/t3/environment")))
    }

    /// Spends the pairing code and returns the sign-in's token, which may only read whatever else the code allows.
    func signIn(code: String, at address: URL, key: T3DeviceKey) async throws -> T3RemoteToken {
        do {
            return try await exchange(at: address, key: key, fields: [
                "subject_token": code,
                "subject_token_type": Self.pairingCodeType,
                "scope": Self.scopes.joined(separator: " "),
                "client_label": Self.clientName,
                "client_device_type": "desktop",
                "client_os": "macOS",
            ])
        } catch T3RemoteError.signInRejected {
            throw T3RemoteError.codeRejected
        }
    }

    /// A fresh token. Asking for one also moves the end of the sign-in to 30 days from now.
    func renewToken(of pairing: T3RemotePairing, at address: URL) async throws -> T3RemoteToken {
        try await exchange(at: address, key: T3DeviceKey(rawRepresentation: pairing.deviceKey), fields: [
            "subject_token": pairing.token,
            "subject_token_type": Self.accessTokenType,
        ])
    }

    /// Opens the live feed. A one-time ticket stands in for the token, which should not appear in an address.
    func connect(to pairing: T3RemotePairing, at address: URL, token: String) async throws -> any T3RemoteSocket {
        let key = try T3DeviceKey(rawRepresentation: pairing.deviceKey)
        let ticketURL = address.appending(path: "api/auth/websocket-ticket/rpc")
        var ticketRequest = request("POST", ticketURL)
        ticketRequest.setValue("DPoP \(token)", forHTTPHeaderField: "Authorization")
        ticketRequest.setValue(try key.proof(method: "POST", url: ticketURL, token: token), forHTTPHeaderField: "DPoP")
        let ticket = (try await send(ticketRequest) as TicketResponse).ticket

        let socketURL = address.appending(path: "ws")
        guard var components = URLComponents(url: socketURL, resolvingAgainstBaseURL: false) else {
            throw T3RemoteError.invalidAddress
        }
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        components.queryItems = [
            URLQueryItem(name: "wsTicket", value: ticket),
            URLQueryItem(name: "orchestrationProtocol", value: String(Self.protocolVersion)),
        ]
        guard let url = components.url else { throw T3RemoteError.invalidAddress }
        var socketRequest = request("GET", url)
        socketRequest.setValue(try key.proof(method: "GET", url: socketURL, token: ticket), forHTTPHeaderField: "DPoP")
        return openSocket(socketRequest)
    }

    private func exchange(at address: URL, key: T3DeviceKey, fields: [String: String]) async throws -> T3RemoteToken {
        let url = address.appending(path: "oauth/token")
        var form = URLComponents()
        form.queryItems = fields
            .merging([
                "grant_type": Self.tokenExchangeGrant,
                "requested_token_type": Self.accessTokenType,
            ]) { field, _ in field }
            .sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }

        var request = request("POST", url)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(try key.proof(method: "POST", url: url), forHTTPHeaderField: "DPoP")
        request.httpBody = form.percentEncodedQuery.map { Data($0.utf8) }
        return try await send(request)
    }

    private func request(_ method: String, _ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = Self.requestTimeout
        return request
    }

    private func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        let (data, response) = try await fetch(request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw T3RemoteError.unexpectedResponse }
        if Self.rejectedStatuses.contains(status) {
            let refusal = try? JSONDecoder().decode(Refusal.self, from: data)
            throw refusal?.dpopFailureReason == nil ? T3RemoteError.signInRejected : .unexpectedResponse
        }
        guard Self.successStatuses.contains(status),
              let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            throw T3RemoteError.unexpectedResponse
        }
        return decoded
    }
}

/// T3 Code answers these calls itself. Following a redirect could hand a pairing code to another server.
private nonisolated final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
