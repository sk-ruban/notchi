import XCTest
@testable import notchi

final class T3RemoteThreadDiffTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let beforeQuestion = "2027-01-15T07:58:00.000Z"
    private static let afterQuestion = "2027-01-15T07:59:30.000Z"
    private static let approval = T3RemoteThread.PendingRequest(kind: "command")
    private static let question = T3RemoteThread.PendingRequest(kind: "user_input", createdAt: "2027-01-15T07:59:00.000Z")
    private static let password = T3RemoteThread.PendingRequest(kind: "user_input", userOnly: true)

    func testThreadFoundWorkingStartsWorking() {
        let working = makeThread("a", "running")

        XCTAssertEqual(changes(from: [], to: [working]), [.working(working)])
    }

    func testThreadFoundFinishedChangesNothing() {
        XCTAssertEqual(changes(from: [], to: [makeThread("a", "completed")]), [])
    }

    func testThreadFoundWaitingForTheUserIsReported() {
        let waiting = makeThread("a", "running", request: Self.approval)

        XCTAssertEqual(changes(from: [], to: [waiting]), [.waitingForUser(waiting)])
    }

    func testThreadThatStopsWorkingFinished() {
        let finished = makeThread("a", "completed")

        XCTAssertEqual(changes(from: [makeThread("a", "running")], to: [finished]), [.finished(finished)])
    }

    func testAnsweredThreadResumesItsRun() {
        let answered = makeThread("a", "running")

        XCTAssertEqual(changes(from: [makeThread("a", "running", request: Self.approval)], to: [answered]), [.resumed(answered)])
    }

    func testThreadThatDropsItsQuestionForANewRunStartsWorking() {
        let restarted = makeThread("a", "running", run: "run-2")

        XCTAssertEqual(changes(from: [makeThread("a", "running", request: Self.approval)], to: [restarted]), [.working(restarted)])
    }

    func testThreadThatLeavesTheListEnded() {
        let thread = makeThread("a", "running")

        XCTAssertEqual(changes(from: [thread], to: []), [.ended(thread)])
    }

    func testThreadHandedToAnotherAgentStartsOverWithItsMascot() {
        let claude = makeThread("a", "running")
        let codex = makeThread("a", "running", agent: "codex")

        XCTAssertEqual(changes(from: [claude], to: [codex]), [.ended(claude), .working(codex)])
    }

    func testThreadsT3CodeKeepsOutOfItsListAreNotFollowed() {
        let sideChat = makeThread("side", "running", lineage: .init(parentThreadId: "a", relationshipToParent: "fork", sideChat: true))
        let workflowStep = makeThread("step", "running", lineage: .init(parentThreadId: "a", workflowStep: true))
        let unknownAgent = makeThread("c", "running", agent: "cursor")

        XCTAssertEqual(changes(from: [], to: [sideChat, workflowStep, unknownAgent]), [])
    }

    func testThreadThatGoesStraightIntoItsNextRunStartsAnotherRun() {
        let next = makeThread("a", "running", run: "run-2")

        XCTAssertEqual(changes(from: [makeThread("a", "running")], to: [next]), [.startedAnotherRun(next)])
    }

    func testThreadBetweenTwoRunsChangesNothing() {
        XCTAssertEqual(changes(from: [makeThread("a", "running")], to: [makeThread("a", "queued", run: nil)]), [])
    }

    func testBusySubagentsCountTowardTheirTopmostThread() {
        let expectedParentIds = ["a": nil, "b": "a", "c": "a"]
        let finished = makeSubagent("d", of: "a", status: "completed")

        let tracked = track([makeThread("a", "running"), makeSubagent("b", of: "a"), makeSubagent("c", of: "b"), finished])

        XCTAssertEqual(tracked.mapValues(\.parentId), expectedParentIds)
    }

    func testThreadWaitsForTheUserWhenItsSubagentNeedsAnApproval() {
        let parent = makeThread("a", "running")

        XCTAssertEqual(
            changes(from: [parent, makeSubagent("b", of: "a")], to: [parent, makeSubagent("b", of: "a", request: Self.approval)]),
            [.waitingForUser(parent)]
        )
    }

    func testThreadWaitsForTheUserWhenItsSubagentNeedsAPassword() {
        let tracked = track([makeThread("a", "running"), makeSubagent("b", of: "a", request: Self.password)])

        XCTAssertEqual(tracked["a"]?.activity, .waitingForUser)
    }

    func testSubagentsQuestionIsLeftToItsThreadWhileThatWorks() {
        let tracked = track([makeThread("a", "running"), makeSubagent("b", of: "a", request: Self.question)])

        XCTAssertEqual(tracked.mapValues(\.activity), ["a": .working, "b": .working])
    }

    func testSubagentsQuestionIsLeftToItsIdleThreadUntilThatHadItsTurn() {
        var idle = makeThread("a", "completed")
        idle.latestRunRequestedAt = Self.beforeQuestion

        let tracked = track([idle, makeSubagent("b", of: "a", request: Self.question)])

        XCTAssertEqual(tracked.mapValues(\.activity), ["a": .finished, "b": .working])
    }

    func testSubagentsQuestionIsLeftToItsThreadWhileThatTurnIsQueued() {
        var woken = makeThread("a", "queued")
        woken.latestRunRequestedAt = Self.afterQuestion

        let tracked = track([woken, makeSubagent("b", of: "a", request: Self.question)])

        XCTAssertEqual(tracked["a"]?.activity, .working)
    }

    func testSubagentsQuestionWaitsForTheUserOnceItsThreadHadItsTurn() {
        var idle = makeThread("a", "completed")
        idle.latestRunRequestedAt = Self.afterQuestion

        let tracked = track([idle, makeSubagent("b", of: "a", request: Self.question)])

        XCTAssertEqual(tracked["a"]?.activity, .waitingForUser)
    }

    func testSubagentsQuestionWaitsForTheUserWhoStoppedItsThread() {
        var stopped = makeThread("a", "interrupted")
        stopped.latestRunRequestedAt = Self.beforeQuestion
        stopped.latestRunCompletedAt = Self.afterQuestion

        let tracked = track([stopped, makeSubagent("b", of: "a", request: Self.question)])

        XCTAssertEqual(tracked["a"]?.activity, .waitingForUser)
    }

    func testNestedSubagentsQuestionIsLeftToAThreadAboveThatWorks() {
        var idle = makeSubagent("b", of: "a", status: "completed")
        idle.latestRunRequestedAt = Self.afterQuestion

        let tracked = track([makeThread("a", "running"), idle, makeSubagent("c", of: "b", request: Self.question)])

        XCTAssertEqual(tracked["a"]?.activity, .working)
    }

    func testRequestASubagentFinishedWithoutDoesNotKeepItBusy() {
        for request in [Self.approval, Self.question] {
            let tracked = track([makeThread("a", "running"), makeSubagent("b", of: "a", status: "completed", request: request)])

            XCTAssertEqual(tracked.keys.sorted(), ["a"], request.kind)
        }
    }

    func testApprovalWaitsForTheUserAfterASubagentsRunWhileItsOwnSubagentsWork() {
        var finished = makeSubagent("b", of: "a", status: "completed", request: Self.approval)
        finished.runningSubagentCount = 1

        XCTAssertEqual(track([makeThread("a", "running"), finished])["a"]?.activity, .waitingForUser)
    }

    // MARK: - Helpers

    private func track(_ threads: [T3RemoteThread]) -> [String: T3RemoteTrackedThread] {
        T3RemoteThreadDiff.trackedThreads(in: Dictionary(uniqueKeysWithValues: threads.map { ($0.id, $0) }), at: Self.now)
    }

    private func changes(from old: [T3RemoteThread], to new: [T3RemoteThread]) -> [T3RemoteChange] {
        T3RemoteThreadDiff.changes(from: track(old), to: track(new))
    }

    private func makeThread(
        _ id: String,
        _ status: String,
        request: T3RemoteThread.PendingRequest? = nil,
        run: String? = "run-1",
        agent: String = "claudeAgent",
        lineage: T3RemoteThread.Lineage? = nil
    ) -> T3RemoteThread {
        T3RemoteThread(
            id: id,
            title: "Thread \(id)",
            providerInstanceId: agent,
            status: status,
            activeRunId: run,
            pendingRuntimeRequest: request,
            lineage: lineage
        )
    }

    private func makeSubagent(
        _ id: String,
        of parentId: String,
        status: String = "running",
        request: T3RemoteThread.PendingRequest? = nil
    ) -> T3RemoteThread {
        makeThread(id, status, request: request, lineage: .init(parentThreadId: parentId, relationshipToParent: "subagent"))
    }
}
