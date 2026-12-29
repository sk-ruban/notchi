import XCTest
@testable import notchi

@MainActor
final class SubagentLayoutTests: XCTestCase {
    private static let spriteSize: CGFloat = 64
    private static let miniSize: CGFloat = 40
    private static let islandWidth: CGFloat = 440
    private static let hiddenEdgeWidth: CGFloat = 19

    func testMinisAreAWholeNumberOfPointsWideAtBothPanelSizes() {
        let expectedWidths: [CGFloat] = [40, 45]

        let widths = [ExpandedPanelScale.standard, .large].map {
            SpriteLayout.size * SpriteLayout.spriteScale(panelScale: $0.multiplier) * SubagentLayout.scale
        }

        XCTAssertEqual(widths, expectedWidths)
    }

    func testAllThreeMinisOfSessionsAtEitherEdgeStayInTheVisibleIsland() {
        let expectedVisibleCount = 3
        let edgeInset = Self.hiddenEdgeWidth + Self.miniSize / 2
        let fullyVisibleCenters = edgeInset...(Self.islandWidth - edgeInset)

        for xPosition: CGFloat in [0.05, 0.95] {
            let sprite = Self.islandWidth / 2 + SpriteLayout.xOffset(xPosition: xPosition, totalWidth: Self.islandWidth)
            let visible = xOffsets([(xPosition, 3)])[0].filter { fullyVisibleCenters.contains(sprite + $0) }

            XCTAssertEqual(visible.count, expectedVisibleCount, "session at \(xPosition)")
        }
    }

    func testNeighboringMinisOfOneSessionStandAFullMiniApart() {
        let expectedSteps = [Self.miniSize, Self.miniSize]

        let offsets = xOffsets([(0.05, 3)])[0]

        assertEqual(zip(offsets.dropFirst(), offsets).map { $0 - $1 }, expectedSteps)
    }

    func testMinisStandOnTheSideAwayFromANeighboringSession() {
        let expectedOffsets: [CGFloat] = [42.24, 82.24]

        let offsets = xOffsets([(0.33, 0), (0.5, 2)])[1]

        assertEqual(offsets, expectedOffsets)
    }

    func testMinisLeaveASpotAnotherSessionsMiniAlreadyTook() {
        let expectedOffsets: [[CGFloat]] = [[42.24], [42.24]]

        let offsets = xOffsets([(0.3, 1), (0.58, 1)])

        zip(offsets, expectedOffsets).forEach(assertEqual)
    }

    func testOnlyThreeMinisArePlacedPerSession() {
        let expectedCount = 3

        XCTAssertEqual(xOffsets([(0.5, 6)])[0].count, expectedCount)
    }

    private func xOffsets(_ sessions: [(xPosition: CGFloat, subagentCount: Int)]) -> [[CGFloat]] {
        SubagentLayout.xOffsets(
            for: sessions,
            spriteSize: Self.spriteSize,
            islandWidth: Self.islandWidth,
            hiddenEdgeWidth: Self.hiddenEdgeWidth
        )
    }

    private func assertEqual(_ offsets: [CGFloat], _ expected: [CGFloat]) {
        XCTAssertEqual(offsets.count, expected.count)
        for (offset, expectedOffset) in zip(offsets, expected) {
            XCTAssertEqual(offset, expectedOffset, accuracy: 0.001)
        }
    }

    func testActiveSubagentsAreOrderedByWhenTheyStarted() {
        let expectedOrder = ["agent-c", "agent-a", "agent-b"]
        let session = SessionData(sessionId: "session-1", cwd: "/tmp/project")

        for id in ["agent-c", "agent-a", "agent-b"] {
            session.startSubagent(id: id, type: "Explore")
            Thread.sleep(forTimeInterval: 0.001)
        }

        XCTAssertEqual(session.activeSubagents.map(\.id), expectedOrder)
    }
}
