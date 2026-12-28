import XCTest
@testable import notchi

@MainActor
final class ActivityFeedTests: XCTestCase {
    func testParallelSubagentsShareOneCardInPlaceOfTheirAgentCalls() {
        let expectedFeed = ["agent-1+agent-2"]
        let session = SessionData(sessionId: "session-1", cwd: "/tmp/project")
        callAgent(in: session, toolUseId: "tu-1")
        callAgent(in: session, toolUseId: "tu-2")

        session.startSubagent(id: "agent-1", type: "Explore")
        session.startSubagent(id: "agent-2", type: "Explore")

        XCTAssertEqual(summary(of: session), expectedFeed)
    }

    func testSubagentJoiningACardBecomesItsLatestEntry() {
        let expectedLatestEntryId = "agent-2"
        let session = SessionData(sessionId: "session-1", cwd: "/tmp/project")
        session.startSubagent(id: "agent-1", type: "Explore")
        Thread.sleep(forTimeInterval: 0.001)

        session.startSubagent(id: "agent-2", type: "Explore")

        XCTAssertEqual(ActivityItem.feed(of: session).last?.latestEntryId, expectedLatestEntryId)
    }

    func testParentActivityBetweenSubagentsSplitsTheirCards() {
        let expectedFeed = ["agent-1", "Read", "agent-2"]
        let session = SessionData(sessionId: "session-1", cwd: "/tmp/project")

        session.startSubagent(id: "agent-1", type: "Explore")
        Thread.sleep(forTimeInterval: 0.001)
        session.recordPreToolUse(tool: "Read", toolInput: nil, toolUseId: "read-1")
        Thread.sleep(forTimeInterval: 0.001)
        session.startSubagent(id: "agent-2", type: "Explore")

        XCTAssertEqual(summary(of: session), expectedFeed)
    }

    func testAgentCallThatStartedNoSubagentKeepsItsOwnRow() {
        let expectedFeed = ["Agent"]
        let session = SessionData(sessionId: "session-1", cwd: "/tmp/project")

        callAgent(in: session, toolUseId: "tu-1")

        XCTAssertEqual(summary(of: session), expectedFeed)
    }

    private func callAgent(in session: SessionData, toolUseId: String) {
        session.recordSubagentSpawn(toolUseId: toolUseId, type: "Explore", description: "Look around")
        session.recordPreToolUse(tool: "Agent", toolInput: ["description": "Look around"], toolUseId: toolUseId)
    }

    private func summary(of session: SessionData) -> [String] {
        ActivityItem.feed(of: session).map { item in
            switch item {
            case .tool(let event): event.tool ?? ""
            case .assistant(let message): message.text
            case .subagents(let subagents): subagents.map(\.id).joined(separator: "+")
            }
        }
    }
}
