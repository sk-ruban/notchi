import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class SessionColorStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "SessionColorStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testNamedSessionIsKeyedByItsClaudeSessionName() {
        let session = SessionData(sessionId: "named", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(SessionColorStore.key(for: session), "name:billing-fix")
    }

    func testUnnamedSessionIsKeyedByItsDirectory() {
        let session = SessionData(sessionId: "unnamed", provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(SessionColorStore.key(for: session), "dir:/tmp/project")
    }

    func testSessionHasNoColorUntilOneIsPicked() {
        let store = SessionColorStore(defaults: defaults)
        let session = SessionData(sessionId: "fresh", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(store.color(for: session))
        XCTAssertNil(store.spriteHueRotation(for: session))
    }

    func testPickedColorSurvivesANewStoreAndANewSessionWithTheSameName() {
        let first = SessionData(sessionId: "first-run", provider: .claude, cwd: "/tmp/project")
        first.updateClaudeSessionName("billing-fix")
        SessionColorStore(defaults: defaults).setColor(.green, for: first)

        let restarted = SessionData(sessionId: "second-run", provider: .claude, cwd: "/tmp/other")
        restarted.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(SessionColorStore(defaults: defaults).color(for: restarted), .green)
    }

    func testPickingDefaultClearsTheColor() {
        let store = SessionColorStore(defaults: defaults)
        let session = SessionData(sessionId: "cleared", provider: .claude, cwd: "/tmp/project")
        store.setColor(.blue, for: session)

        store.setColor(nil, for: session)

        XCTAssertNil(store.color(for: session))
        XCTAssertNil(SessionColorStore(defaults: defaults).color(for: session))
    }

    func testUnknownStoredColorIsIgnored() {
        defaults.set(["dir:/tmp/project": "chartreuse"], forKey: SessionColorStore.defaultsKey)
        let session = SessionData(sessionId: "legacy", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(SessionColorStore(defaults: defaults).color(for: session))
    }

    // The base hues were measured from the sprite sheets, so a color close to a family's own barely moves it.
    func testPickingAFamilysOwnColorBarelyRotatesIt() {
        XCTAssertLessThan(abs(ClaudeAccountColor.orange.spriteHueRotation(from: .claude).degrees), 15)
        XCTAssertLessThan(abs(ClaudeAccountColor.blue.spriteHueRotation(from: .codex).degrees), 15)
    }

    func testPickingADifferentColorRotatesTheSprite() {
        XCTAssertGreaterThan(abs(ClaudeAccountColor.blue.spriteHueRotation(from: .claude).degrees), 90)
    }
}
