import os
import XCTest
@testable import notchi

final class DevinCloudAPITests: XCTestCase {
    private static let identity = DevinCloudIdentity(userId: "user-1", orgId: "org_billing", sessionsOrgId: "org_1")
    private static let updatedAfter = Date(timeIntervalSince1970: 1_700_000_000)
    private static let sessionA = #"{"session_id": "a", "url": "https://app.devin.ai/sessions/a", "status": "running"}"#
    private static let messageM1 = #"{"event_id": "m1", "source": "user", "message": "Fix it", "created_at": 10}"#
    private static let messageM2 = #"{"event_id": "m2", "source": "devin", "message": "Fixed", "created_at": 20}"#
    private static let sessionB = #"{"session_id": "b", "url": "https://app.devin.ai/sessions/b", "status": "exit"}"#

    func testSessionsRequestAsksForTheOwnersUnarchivedSessionsUpdatedSinceTheGivenTime() throws {
        let expectedURL = "https://api.devin.ai/v3/organizations/org_1/sessions"
            + "?first=200&updated_after=1700000000&is_archived=false&user_ids=user-1"

        let request = try DevinCloudAPI.sessionsRequest(
            token: "cog_test",
            identity: Self.identity,
            updatedAfter: Self.updatedAfter,
            cursor: nil
        )

        XCTAssertEqual(request.url?.absoluteString, expectedURL)
    }

    func testSessionsRequestSendsTheTokenAsABearerHeader() throws {
        let expectedAuthorization = "Bearer cog_test"

        let request = try DevinCloudAPI.sessionsRequest(
            token: "cog_test",
            identity: Self.identity,
            updatedAfter: Self.updatedAfter,
            cursor: nil
        )

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), expectedAuthorization)
    }

    func testSessionsRequestForAServiceUserListsItsWholeOrganization() throws {
        let expectedURL = "https://api.devin.ai/v3/organizations/org_billing/sessions"
            + "?first=200&updated_after=1700000000&is_archived=false"
        let serviceUser = DevinCloudIdentity(userId: nil, orgId: "org_billing", sessionsOrgId: nil)

        let request = try DevinCloudAPI.sessionsRequest(
            token: "cog_test",
            identity: serviceUser,
            updatedAfter: Self.updatedAfter,
            cursor: nil
        )

        XCTAssertEqual(request.url?.absoluteString, expectedURL)
    }

    func testSessionsRequestWithoutAnOrganizationThrowsInvalidResponse() {
        let identity = DevinCloudIdentity(userId: "user-1", orgId: nil, sessionsOrgId: nil)

        XCTAssertThrowsError(try DevinCloudAPI.sessionsRequest(
            token: "cog_test",
            identity: identity,
            updatedAfter: Self.updatedAfter,
            cursor: nil
        )) { error in
            XCTAssertEqual(error as? DevinCloudAPIError, .invalidResponse)
        }
    }

    func testIdentityDecodesTheTokenOwner() async throws {
        let expectedIdentity = Self.identity
        let api = makeAPI(responses: [
            (200, #"{"principal_type": "pat_user", "user_id": "user-1", "org_id": "org_billing", "devin_sessions_org_id": "org_1"}"#),
        ])

        let identity = try await api.identity(token: "cog_test")

        XCTAssertEqual(identity, expectedIdentity)
    }

    func testSessionsCollectsEveryPage() async throws {
        let expectedIds = ["a", "b"]
        let api = makeAPI(responses: [
            (200, #"{"items": [\#(Self.sessionA)], "has_next_page": true, "end_cursor": "c1"}"#),
            (200, #"{"items": [\#(Self.sessionB)], "has_next_page": false, "end_cursor": null}"#),
        ])

        let sessions = try await api.sessions(token: "cog_test", identity: Self.identity, updatedAfter: Self.updatedAfter)

        XCTAssertEqual(sessions.map(\.id), expectedIds)
    }

    func testSessionsAsksForTheNextPageWithThePreviousPagesCursor() async throws {
        let expectedCursors: [String?] = [nil, "c1"]
        let requests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
        let api = makeAPI(recordingInto: requests, responses: [
            (200, #"{"items": [\#(Self.sessionA)], "has_next_page": true, "end_cursor": "c1"}"#),
            (200, #"{"items": [], "has_next_page": false, "end_cursor": null}"#),
        ])

        _ = try await api.sessions(token: "cog_test", identity: Self.identity, updatedAfter: Self.updatedAfter)

        let cursors = requests.withLock { $0 }.map { request in
            URLComponents(url: request.url ?? DevinCloudAPI.baseURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "after" }?.value
        }
        XCTAssertEqual(cursors, expectedCursors)
    }

    func testSessionsStopsAskingAtThePageLimit() async {
        let expectedRequestCount = 5
        let requests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
        let api = makeAPI(recordingInto: requests, responses: Array(repeating: Self.endlessSessionsPage, count: 8))

        _ = try? await api.sessions(token: "cog_test", identity: Self.identity, updatedAfter: Self.updatedAfter)

        XCTAssertEqual(requests.withLock { $0.count }, expectedRequestCount)
    }

    func testSessionListLongerThanThePageLimitThrowsIncompleteList() async {
        let api = makeAPI(responses: Array(repeating: Self.endlessSessionsPage, count: 8))

        do {
            _ = try await api.sessions(token: "cog_test", identity: Self.identity, updatedAfter: Self.updatedAfter)
            XCTFail("A list cut short should throw")
        } catch {
            XCTAssertEqual(error as? DevinCloudAPIError, .incompleteList)
        }
    }

    private static let endlessSessionsPage = (status: 200, body: #"{"items": [], "has_next_page": true, "end_cursor": "again"}"#)

    func testMessagesOnOnePageAreReadToTheEndFromTheStart() async throws {
        let expectedRead = DevinCloudMessagesRead(
            messages: [DevinCloudMessage(id: "m1", source: "user", text: "Fix it", createdAt: 10)],
            resumeCursor: nil,
            reachedEnd: true
        )
        let api = makeAPI(responses: [(200, #"{"items": [\#(Self.messageM1)], "has_next_page": false, "end_cursor": null}"#)])

        let read = try await api.messages(token: "cog_test", identity: Self.identity, sessionId: "abc", after: nil)

        XCTAssertEqual(read, expectedRead)
    }

    func testMessagesAcrossPagesResumeFromTheLastPagesCursor() async throws {
        let expectedRead = DevinCloudMessagesRead(
            messages: [
                DevinCloudMessage(id: "m1", source: "user", text: "Fix it", createdAt: 10),
                DevinCloudMessage(id: "m2", source: "devin", text: "Fixed", createdAt: 20),
            ],
            resumeCursor: "c1",
            reachedEnd: true
        )
        let api = makeAPI(responses: [
            (200, #"{"items": [\#(Self.messageM1)], "has_next_page": true, "end_cursor": "c1"}"#),
            (200, #"{"items": [\#(Self.messageM2)], "has_next_page": false, "end_cursor": null}"#),
        ])

        let read = try await api.messages(token: "cog_test", identity: Self.identity, sessionId: "abc", after: nil)

        XCTAssertEqual(read, expectedRead)
    }

    func testMessagesReadFromACursorAskForThatSessionsPageAfterIt() async throws {
        let expectedURLs = ["https://api.devin.ai/v3/organizations/org_1/sessions/abc/messages?first=200&after=c1"]
        let requests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
        let api = makeAPI(recordingInto: requests, responses: [
            (200, #"{"items": [], "has_next_page": false, "end_cursor": null}"#),
        ])

        _ = try await api.messages(token: "cog_test", identity: Self.identity, sessionId: "abc", after: "c1")

        XCTAssertEqual(requests.withLock { $0 }.map { $0.url?.absoluteString }, expectedURLs)
    }

    func testMessagesStoppedByThePageLimitHaveNotReachedTheEnd() async throws {
        let expectedRead = DevinCloudMessagesRead(messages: [], resumeCursor: "again", reachedEnd: false)
        let endlessPage = (200, #"{"items": [], "has_next_page": true, "end_cursor": "again"}"#)
        let api = makeAPI(responses: Array(repeating: endlessPage, count: 8))

        let read = try await api.messages(token: "cog_test", identity: Self.identity, sessionId: "abc", after: nil)

        XCTAssertEqual(read, expectedRead)
    }

    func testEachFailureStatusThrowsItsError() async {
        let expectedErrors: [(status: Int, error: DevinCloudAPIError)] = [
            (401, .tokenRejected),
            (403, .tokenRejected),
            (429, .rateLimited),
            (500, .unexpectedStatus(500)),
        ]

        for expected in expectedErrors {
            let api = makeAPI(responses: [(expected.status, #"{"detail": "no"}"#)])

            do {
                _ = try await api.identity(token: "cog_test")
                XCTFail("HTTP \(expected.status) should throw")
            } catch {
                XCTAssertEqual(error as? DevinCloudAPIError, expected.error, "HTTP \(expected.status)")
            }
        }
    }

    func testUnreadableSessionListThrowsInvalidResponse() async {
        let api = makeAPI(responses: [(200, #"{"items": "not a list"}"#)])

        do {
            _ = try await api.sessions(token: "cog_test", identity: Self.identity, updatedAfter: Self.updatedAfter)
            XCTFail("An unreadable list should throw")
        } catch {
            XCTAssertEqual(error as? DevinCloudAPIError, .invalidResponse)
        }
    }

    /// Answers each request with the next canned response.
    private func makeAPI(
        recordingInto requests: OSAllocatedUnfairLock<[URLRequest]> = OSAllocatedUnfairLock(initialState: []),
        responses: [(status: Int, body: String)]
    ) -> DevinCloudAPI {
        DevinCloudAPI(fetch: { request in
            let index = requests.withLock { recorded in
                recorded.append(request)
                return recorded.count - 1
            }
            let response = responses[min(index, responses.count - 1)]
            let httpResponse = try XCTUnwrap(HTTPURLResponse(
                url: request.url ?? DevinCloudAPI.baseURL,
                statusCode: response.status,
                httpVersion: nil,
                headerFields: nil
            ))
            return (Data(response.body.utf8), httpResponse)
        })
    }
}
