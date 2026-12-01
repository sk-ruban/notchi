import XCTest
@testable import notchi

@MainActor
final class GrassIslandHoverLabelTests: XCTestCase {
    func testHoveredSpriteShowsTheClaudeSessionName() {
        let session = SessionData(sessionId: "named", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(GrassIslandView.hoverLabel(for: session), "billing-fix")
    }

    func testHoveredSpriteWithoutANameShowsItsFolder() {
        let session = SessionData(sessionId: "unnamed", provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(GrassIslandView.hoverLabel(for: session), session.projectName)
    }
}
