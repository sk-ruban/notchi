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

    func testPickIsSavedUnderTheConversationAndItsName() {
        let session = SessionData(sessionId: "named", provider: .claude, cwd: "/tmp/project")
        session.updateClaudeSessionName("billing-fix")
        let unnamed = SessionData(sessionId: "unnamed", provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(SessionLookKey.picks(for: session), ["id:named", "name:billing-fix"])
        XCTAssertEqual(SessionLookKey.picks(for: unnamed), ["id:unnamed"])
    }

    // Each conversation in a folder has its own look, so a pick for one must not repaint the others.
    func testPickedColorStaysWithItsConversation() {
        let store = SessionColorStore(defaults: defaults)
        let picked = SessionData(sessionId: "picked", provider: .claude, cwd: "/tmp/project")
        let neighbor = SessionData(sessionId: "neighbor", provider: .claude, cwd: "/tmp/project")

        store.setColor(.teal, for: picked)

        XCTAssertEqual(store.color(for: picked), .teal)
        XCTAssertNil(store.color(for: neighbor))
    }

    func testPickedColorSurvivesARename() {
        let session = SessionData(sessionId: "renamed", provider: .claude, cwd: "/tmp/project")
        SessionColorStore(defaults: defaults).setColor(.pink, for: session)

        session.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(SessionColorStore(defaults: defaults).color(for: session), .pink)
    }

    // Picks used to be saved by folder when the session had no name; those still apply until cleared.
    func testColorPickedForAFolderBeforeStillAppliesToItsUnnamedSessions() {
        defaults.set(["dir:/tmp/project": "green"], forKey: SessionColorStore.defaultsKey)
        let store = SessionColorStore(defaults: defaults)
        let unnamed = SessionData(sessionId: "unnamed", provider: .claude, cwd: "/tmp/project")
        let named = SessionData(sessionId: "named", provider: .claude, cwd: "/tmp/project")
        named.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(store.color(for: unnamed), .green)
        XCTAssertNil(store.color(for: named))

        store.setColor(nil, for: unnamed)

        XCTAssertNil(SessionColorStore(defaults: defaults).color(for: unnamed))
    }

    func testSessionHasNoColorUntilOneIsPicked() {
        let store = SessionColorStore(defaults: defaults)
        let session = SessionData(sessionId: "fresh", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(store.color(for: session))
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
    func testPickingAFamilysOwnColorBarelyRotatesIt() throws {
        XCTAssertLessThan(abs(try XCTUnwrap(ClaudeAccountColor.orange.spriteHueRotation(from: .claude)).degrees), 15)
        XCTAssertLessThan(abs(try XCTUnwrap(ClaudeAccountColor.blue.spriteHueRotation(from: .codex)).degrees), 15)
    }

    func testPickingADifferentColorRotatesTheSprite() throws {
        XCTAssertGreaterThan(abs(try XCTUnwrap(ClaudeAccountColor.blue.spriteHueRotation(from: .claude)).degrees), 90)
    }

    func testWhiteAndBlackCatsAreNeverTinted() {
        XCTAssertNil(ClaudeAccountColor.blue.spriteHueRotation(from: .catWhite))
        XCTAssertNil(ClaudeAccountColor.blue.spriteHueRotation(from: .catBlack))
    }
}
