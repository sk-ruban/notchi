import XCTest
@testable import notchi

final class DevinCloudSessionTests: XCTestCase {
    func testDecodesASessionFromDevinsList() throws {
        let expectedSession = DevinCloudSession(
            id: "cba794",
            status: "running",
            statusDetail: "waiting_for_user",
            title: "Fix misaligned icon",
            parentSessionId: "723b54",
            pullRequests: [.init(url: "https://github.com/acme/app/pull/128", state: "open")],
            updatedAt: 1_796_375_903,
            createdAt: 1_796_370_000,
            isArchived: false,
            mode: "fusion",
            onDemandUsage: 30.79
        )
        let json = Data("""
            {
              "session_id": "cba794", "url": "https://app.devin.ai/sessions/cba794",
              "status": "running", "status_detail": "waiting_for_user", "title": "Fix misaligned icon",
              "parent_session_id": "723b54", "child_session_ids": [], "tags": [], "acus_consumed": 0.0,
              "created_at": 1796370000, "updated_at": 1796375903, "origin": "webapp", "is_archived": false,
              "devin_mode": "fusion", "on_demand_usage": 30.79,
              "pull_requests": [{"pr_url": "https://github.com/acme/app/pull/128", "pr_state": "open"}]
            }
            """.utf8)

        let session = try JSONDecoder().decode(DevinCloudSession.self, from: json)

        XCTAssertEqual(session, expectedSession)
    }

    func testDecodesASessionThatHasOnlyItsRequiredFields() throws {
        let expectedSession = DevinCloudSession(id: "a", status: "new")
        let json = Data(#"{"session_id": "a", "status": "new", "title": null}"#.utf8)

        let session = try JSONDecoder().decode(DevinCloudSession.self, from: json)

        XCTAssertEqual(session, expectedSession)
    }

    func testActivityFollowsStatusAndStatusDetail() {
        let expectedActivities: [(status: String, detail: String?, activity: DevinCloudActivity?)] = [
            ("new", nil, .working),
            ("claimed", nil, .working),
            ("resuming", nil, .working),
            ("running", nil, .working),
            ("running", "working", .working),
            ("running", "waiting_for_user", .waitingForUser),
            ("running", "waiting_for_approval", .waitingForUser),
            ("running", "finished", .waitingForUser),
            ("suspended", "inactivity", nil),
            ("suspended", "user_request", nil),
            ("exit", nil, nil),
            ("error", nil, nil),
            ("a_status_devin_adds_later", "working", nil),
        ]

        for expected in expectedActivities {
            let session = DevinCloudSession(id: "a", status: expected.status, statusDetail: expected.detail)

            XCTAssertEqual(session.activity, expected.activity, "\(expected.status)/\(expected.detail ?? "nil")")
        }
    }

    func testArchivedSessionIsNotLiveEvenWhileDevinReportsItRunning() {
        let session = DevinCloudSession(id: "a", status: "running", statusDetail: "working", isArchived: true)

        XCTAssertNil(session.activity)
    }

    func testInfoShowsTheNewestOpenPullRequest() {
        let expectedPullRequest = GitPullRequest(number: 3, url: "https://github.com/acme/app/pull/3")
        let session = makeSession(pullRequests: [
            .init(url: "https://github.com/acme/app/pull/1", state: "merged"),
            .init(url: "https://github.com/acme/app/pull/2", state: "open"),
            .init(url: "https://github.com/acme/app/pull/3", state: "open"),
            .init(url: "https://github.com/acme/app/pull/4", state: "merged"),
        ])

        XCTAssertEqual(session.info.pullRequest, expectedPullRequest)
    }

    func testInfoShowsTheNewestPullRequestWhenNoneIsOpen() {
        let expectedPullRequest = GitPullRequest(number: 2, url: "https://github.com/acme/app/pull/2")
        let session = makeSession(pullRequests: [
            .init(url: "https://github.com/acme/app/pull/1", state: "merged"),
            .init(url: "https://github.com/acme/app/pull/2", state: "closed"),
        ])

        XCTAssertEqual(session.info.pullRequest, expectedPullRequest)
    }

    func testInfoHasNoPullRequestWhenItsURLDoesNotEndInANumber() {
        let session = makeSession(pullRequests: [.init(url: "https://github.com/acme/app/pulls", state: "open")])

        XCTAssertNil(session.info.pullRequest)
    }

    func testInfoHasNoPullRequestWhenTheSessionOpenedNone() {
        XCTAssertNil(makeSession(pullRequests: []).info.pullRequest)
    }

    func testDecodesAMessageFromDevinsList() throws {
        let expectedMessage = DevinCloudMessage(id: "event-1", source: "devin", text: "Pushed the fix.", createdAt: 1_796_377_433)
        let json = Data("""
            {"event_id": "event-1", "source": "devin", "message": "Pushed the fix.", "created_at": 1796377433,
             "origin": null, "user_id": null, "username": null}
            """.utf8)

        let message = try JSONDecoder().decode(DevinCloudMessage.self, from: json)

        XCTAssertEqual(message, expectedMessage)
    }

    func testLatestTurnIsTheLastUserMessageAndDevinsRepliesAfterIt() {
        let expectedTurn = DevinCloudTurn(
            prompt: Self.message("u2", from: "user"),
            replies: [Self.message("d2", from: "devin"), Self.message("d3", from: "devin")]
        )
        let messages = [
            Self.message("u1", from: "user"), Self.message("d1", from: "devin"),
            Self.message("u2", from: "user"), Self.message("d2", from: "devin"), Self.message("d3", from: "devin"),
        ]

        XCTAssertEqual(DevinCloudTurn.latest(in: messages, continuing: DevinCloudTurn(), keeping: 10), expectedTurn)
    }

    func testLatestTurnHasNoRepliesWhenTheUserSpokeLast() {
        let expectedTurn = DevinCloudTurn(prompt: Self.message("u1", from: "user"), replies: [])
        let messages = [Self.message("d1", from: "devin"), Self.message("u1", from: "user")]

        XCTAssertEqual(DevinCloudTurn.latest(in: messages, continuing: DevinCloudTurn(), keeping: 10), expectedTurn)
    }

    func testPageWithoutAUserMessageAddsItsNewRepliesToThePreviousTurn() {
        let expectedTurn = DevinCloudTurn(
            prompt: Self.message("u1", from: "user"),
            replies: [Self.message("d1", from: "devin"), Self.message("d2", from: "devin")]
        )
        let previousTurn = DevinCloudTurn(prompt: Self.message("u1", from: "user"), replies: [Self.message("d1", from: "devin")])
        let rereadPage = [Self.message("d1", from: "devin"), Self.message("d2", from: "devin")]

        XCTAssertEqual(DevinCloudTurn.latest(in: rereadPage, continuing: previousTurn, keeping: 10), expectedTurn)
    }

    func testLatestTurnKeepsOnlyTheNewestRepliesToItsPrompt() {
        let expectedTurn = DevinCloudTurn(
            prompt: Self.message("u1", from: "user"),
            replies: [Self.message("d2", from: "devin"), Self.message("d3", from: "devin")]
        )
        let messages = [
            Self.message("u1", from: "user"),
            Self.message("d1", from: "devin"), Self.message("d2", from: "devin"), Self.message("d3", from: "devin"),
        ]

        XCTAssertEqual(DevinCloudTurn.latest(in: messages, continuing: DevinCloudTurn(), keeping: 2), expectedTurn)
    }

    func testContinuedTurnKeepsOnlyTheNewestReplies() {
        let expectedTurn = DevinCloudTurn(
            prompt: Self.message("u1", from: "user"),
            replies: [Self.message("d2", from: "devin"), Self.message("d3", from: "devin")]
        )
        let previousTurn = DevinCloudTurn(
            prompt: Self.message("u1", from: "user"),
            replies: [Self.message("d1", from: "devin"), Self.message("d2", from: "devin")]
        )
        let rereadPage = [Self.message("d2", from: "devin"), Self.message("d3", from: "devin")]

        XCTAssertEqual(DevinCloudTurn.latest(in: rereadPage, continuing: previousTurn, keeping: 2), expectedTurn)
    }

    func testRereadPageDoesNotBringBackRepliesTheTurnAlreadyDropped() {
        let expectedTurn = DevinCloudTurn(
            prompt: Self.message("u1", from: "user"),
            replies: [Self.message("d3", from: "devin"), Self.message("d4", from: "devin")]
        )
        let previousTurn = DevinCloudTurn(
            prompt: Self.message("u1", from: "user"),
            replies: [Self.message("d3", from: "devin"), Self.message("d4", from: "devin")]
        )
        let rereadPage = ["d1", "d2", "d3", "d4"].map { Self.message($0, from: "devin") }

        XCTAssertEqual(DevinCloudTurn.latest(in: rereadPage, continuing: previousTurn, keeping: 2), expectedTurn)
    }

    private static func message(_ id: String, from source: String) -> DevinCloudMessage {
        DevinCloudMessage(id: id, source: source, text: "text of \(id)", createdAt: 1_796_377_433)
    }

    private func makeSession(pullRequests: [DevinCloudSession.PullRequest]) -> DevinCloudSession {
        DevinCloudSession(id: "a", status: "running", pullRequests: pullRequests)
    }
}
