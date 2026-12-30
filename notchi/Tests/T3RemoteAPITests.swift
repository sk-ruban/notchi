import CryptoKit
import Network
import os
import XCTest
@testable import notchi

final class T3RemoteAPITests: XCTestCase {
    private nonisolated static let address = URL(string: "http://100.80.1.2:3773/")!
    private nonisolated static let tokenJSON = #"{"access_token": "token-2", "token_type": "DPoP", "expires_in": 3600, "scope": "orchestration:read"}"#
    private nonisolated static let ticketJSON = #"{"ticket": "ticket-1", "expiresAt": "2026-12-29T10:05:00.000Z"}"#

    // MARK: - Proof

    func testProofIsSignedByTheKeyItNames() throws {
        let proof = try T3DeviceKey().proof(method: "GET", url: Self.address)

        let parts = proof.split(separator: ".").map(String.init)
        let publicKey = try XCTUnwrap(try json(parts[0])["jwk"] as? [String: String])
        let coordinates = try data(base64URL: XCTUnwrap(publicKey["x"])) + data(base64URL: XCTUnwrap(publicKey["y"]))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: data(base64URL: parts[2]))
        XCTAssertTrue(try P256.Signing.PublicKey(rawRepresentation: coordinates)
            .isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    func testProofNamesTheRequestTheTimeAndTheTokenItCarries() throws {
        // SHA-256 of "token-1".
        let expectedTokenHash = "PwiqzhIu4jaEMsHKI6BJvGQLr78A_fM6UkKfOLoS2_k"

        let claims = try claims(of: T3DeviceKey().proof(
            method: "POST",
            url: Self.address.appending(path: "oauth/token"),
            token: "token-1",
            now: Date(timeIntervalSince1970: 1_800_000_000)
        ))

        XCTAssertEqual(claims["htm"] as? String, "POST")
        XCTAssertEqual(claims["htu"] as? String, "http://100.80.1.2:3773/oauth/token")
        XCTAssertEqual(claims["iat"] as? Int, 1_800_000_000)
        XCTAssertEqual(claims["ath"] as? String, expectedTokenHash)
    }

    func testNoTwoProofsShareAnId() throws {
        // T3 Code refuses a proof it has seen.
        let key = T3DeviceKey()

        let ids = try (0..<2).map { _ in try claims(of: key.proof(method: "GET", url: Self.address))["jti"] as? String }

        XCTAssertNotEqual(ids[0], ids[1])
    }

    // MARK: - Sign-in

    func testSigningInSpendsTheCodeAndAsksOnlyToRead() async throws {
        let expectedFields = [
            "grant_type": "urn:ietf:params:oauth:grant-type:token-exchange",
            "requested_token_type": "urn:ietf:params:oauth:token-type:access_token",
            "subject_token": "ABCD2345EFGH",
            "subject_token_type": "urn:t3:params:oauth:token-type:environment-bootstrap",
            "scope": "orchestration:read diagnostics:read",
            "client_label": "Notchi",
            "client_device_type": "desktop",
            "client_os": "macOS",
        ]
        let requests = Requests()

        _ = try await makeAPI(recordingInto: requests).signIn(code: "ABCD2345EFGH", at: Self.address, key: T3DeviceKey())

        XCTAssertEqual(try formFields(of: requests.all[0]), expectedFields)
    }

    func testReadmeGivesTheSamePairingCommandAsTheApp() throws {
        let readme = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("README.md")

        XCTAssertTrue(try String(contentsOf: readme, encoding: .utf8).contains(T3RemoteAPI.pairingCommand))
    }

    func testRenewingTradesTheSavedTokenWithoutNamingAScope() async throws {
        // T3 Code refuses a renewal that names one.
        let expectedFields = [
            "grant_type": "urn:ietf:params:oauth:grant-type:token-exchange",
            "requested_token_type": "urn:ietf:params:oauth:token-type:access_token",
            "subject_token": "token-1",
            "subject_token_type": "urn:ietf:params:oauth:token-type:access_token",
        ]
        let requests = Requests()

        _ = try await makeAPI(recordingInto: requests).renewToken(of: makePairing(), at: Self.address)

        XCTAssertEqual(try formFields(of: requests.all[0]), expectedFields)
    }

    func testRenewingReturnsTheFreshToken() async throws {
        let token = try await makeAPI().renewToken(of: makePairing(), at: Self.address)

        XCTAssertEqual(token.value, "token-2")
    }

    func testFreshTokenOnlyReadsSpendWhereTheSignInMay() async throws {
        let allowed = #"{"access_token": "token-2", "scope": "orchestration:read diagnostics:read"}"#
        let notAllowed = #"{"access_token": "token-2", "scope": "orchestration:read"}"#

        let first = try await makeAPI(body: allowed).renewToken(of: makePairing(), at: Self.address)
        let second = try await makeAPI(body: notAllowed).renewToken(of: makePairing(), at: Self.address)

        XCTAssertEqual([first.canReadSpend, second.canReadSpend], [true, false])
    }

    func testARefusedCodeThrowsCodeRejected() async {
        await assertThrows(.codeRejected) {
            _ = try await self.makeAPI(status: 401).signIn(code: "ABCD2345EFGH", at: Self.address, key: T3DeviceKey())
        }
    }

    func testARefusedRenewalThrowsSignInRejected() async {
        await assertThrows(.signInRejected) { _ = try await self.makeAPI(status: 401).renewToken(of: self.makePairing(), at: Self.address) }
    }

    func testARenewalRefusedOverItsProofDoesNotEndTheSignIn() async {
        // What T3 Code answers when the two Macs' clocks are more than five minutes apart.
        let refusal = """
            {"_tag": "EnvironmentAuthInvalidError", "code": "auth_invalid", "reason": "invalid_credential", "dpopFailureReason": "time_window"}
            """

        await assertThrows(.unexpectedResponse) { _ = try await self.makeAPI(status: 401, body: refusal).renewToken(of: self.makePairing(), at: Self.address) }
    }

    func testAPairingCodeIsNotSentOnToWhereARedirectPoints() async throws {
        let server = try await RedirectingServer.start()
        addTeardownBlock { server.stop() }

        await assertThrows(.unexpectedResponse) {
            _ = try await T3RemoteAPI().signIn(code: "ABCD2345EFGH", at: server.address, key: T3DeviceKey())
        }

        XCTAssertEqual(server.requestedPaths, ["/oauth/token"])
    }

    func testAServerErrorDuringRenewalDoesNotCountAsARefusal() async {
        await assertThrows(.unexpectedResponse) { _ = try await self.makeAPI(status: 503).renewToken(of: self.makePairing(), at: Self.address) }
    }

    // MARK: - Live feed

    func testTheFeedsAddressCarriesATicketInPlaceOfTheToken() async throws {
        let expectedURL = "ws://100.80.1.2:3773/ws?wsTicket=ticket-1&orchestrationProtocol=2"
        let requests = Requests()

        try await connect(to: Self.address, recordingInto: requests)

        XCTAssertEqual(requests.all.last?.url?.absoluteString, expectedURL)
    }

    func testTheFeedOfAnEncryptedAddressIsEncrypted() async throws {
        let expectedURL = "wss://mini.tail1234.ts.net/ws?wsTicket=ticket-1&orchestrationProtocol=2"
        let requests = Requests()

        try await connect(to: XCTUnwrap(URL(string: "https://mini.tail1234.ts.net/")), recordingInto: requests)

        XCTAssertEqual(requests.all.last?.url?.absoluteString, expectedURL)
    }

    func testTheFeedsProofNamesTheAddressAsT3CodeSeesIt() async throws {
        let requests = Requests()

        try await connect(to: Self.address, recordingInto: requests)

        let proof = try XCTUnwrap(requests.all.last?.value(forHTTPHeaderField: "DPoP"))
        XCTAssertEqual(try claims(of: proof)["htu"] as? String, "http://100.80.1.2:3773/ws")
    }

    func testTheTicketIsRequestedWithTheFreshToken() async throws {
        let requests = Requests()

        try await connect(to: Self.address, recordingInto: requests)

        XCTAssertEqual(requests.all.first?.value(forHTTPHeaderField: "Authorization"), "DPoP token-2")
    }

    // MARK: - Helpers

    private nonisolated final class Requests: Sendable {
        private let recorded = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

        var all: [URLRequest] { recorded.withLock { $0 } }

        func append(_ request: URLRequest) {
            recorded.withLock { $0.append(request) }
        }
    }

    private nonisolated struct UnusedSocket: T3RemoteSocket {
        func send(_ text: String) async throws {}
        func receive() async throws -> String { throw T3RemoteError.connectionLost }
        func close() {}
    }

    private func makeAPI(status: Int = 200, body: String? = nil, recordingInto requests: Requests = Requests()) -> T3RemoteAPI {
        T3RemoteAPI(
            fetch: { request in
                requests.append(request)
                let url = try XCTUnwrap(request.url)
                let body = body ?? (url.path.contains("ticket") ? Self.ticketJSON : Self.tokenJSON)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
                return (Data(body.utf8), try XCTUnwrap(response))
            },
            openSocket: { request in
                requests.append(request)
                return UnusedSocket()
            }
        )
    }

    private func makePairing() -> T3RemotePairing {
        T3RemotePairing(
            address: Self.address,
            environmentId: "env-mini",
            machineName: "Mac mini",
            deviceKey: T3DeviceKey().rawRepresentation,
            token: "token-1"
        )
    }

    private func connect(to address: URL, recordingInto requests: Requests) async throws {
        _ = try await makeAPI(recordingInto: requests)
            .connect(to: makePairing(), at: address, token: "token-2")
    }

    private func assertThrows(_ expectedError: T3RemoteError, _ call: () async throws -> Void) async {
        do {
            try await call()
            XCTFail("Should have thrown \(expectedError)")
        } catch {
            XCTAssertEqual(error as? T3RemoteError, expectedError)
        }
    }

    private func formFields(of request: URLRequest) throws -> [String: String] {
        var form = URLComponents()
        form.percentEncodedQuery = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        return Dictionary(uniqueKeysWithValues: (form.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private func claims(of proof: String) throws -> [String: Any] {
        try json(String(proof.split(separator: ".")[1]))
    }

    private func json(_ base64URL: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data(base64URL: base64URL)) as? [String: Any])
    }

    private func data(base64URL text: String) throws -> Data {
        let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return try XCTUnwrap(Data(base64Encoded: base64.padding(toLength: (base64.count + 3) / 4 * 4, withPad: "=", startingAt: 0)))
    }
}

/// A server on this Mac that answers every request by pointing elsewhere on itself.
private nonisolated final class RedirectingServer: Sendable {
    private let listener: NWListener
    private let paths = OSAllocatedUnfairLock<[String]>(initialState: [])

    var requestedPaths: [String] { paths.withLock { $0 } }

    var address: URL {
        URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)/")!
    }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> RedirectingServer {
        let server = try RedirectingServer()
        server.listener.newConnectionHandler = { server.answer($0) }
        await withCheckedContinuation { continuation in
            server.listener.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                server.listener.stateUpdateHandler = nil
                continuation.resume()
            }
            server.listener.start(queue: .global())
        }
        return server
    }

    func stop() {
        listener.cancel()
    }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            self.paths.withLock { $0.append(request.split(separator: " ").dropFirst().first.map(String.init) ?? "") }
            let answer = "HTTP/1.1 307 Temporary Redirect\r\nLocation: /elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
