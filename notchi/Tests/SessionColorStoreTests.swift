import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class SessionColorStoreTests: XCTestCase {
    private static let folder = "/tmp/project"
    private static let sessionName = "billing-fix"
    /// Purple is RGB (175, 135, 255), a hue of 260 degrees, and Claude's sprite is drawn at 19.
    private static let claudeToPurpleDegrees = 241.0
    private static let hueToleranceDegrees = 0.5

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

    private func session(_ id: String, named name: String? = nil) -> SessionData {
        let session = SessionData(sessionId: id, provider: .claude, cwd: Self.folder)
        if let name { session.updateClaudeSessionName(name) }
        return session
    }

    func testAPickDoesNotReachAnotherSessionInTheSameFolder() {
        let store = SessionColorStore(defaults: defaults)

        store.setColor(.purple, for: session("first"))

        XCTAssertNil(store.color(for: session("second")))
    }

    func testAPickSurvivesARestart() {
        SessionColorStore(defaults: defaults).setColor(.purple, for: session("first"))

        XCTAssertEqual(SessionColorStore(defaults: defaults).color(for: session("first")), .purple)
    }

    func testNamingASessionLaterKeepsItsColor() {
        let store = SessionColorStore(defaults: defaults)
        let session = session("first")
        store.setColor(.purple, for: session)

        session.updateClaudeSessionName(Self.sessionName)

        XCTAssertEqual(store.color(for: session), .purple)
    }

    func testANewSessionTakesTheColorPickedForItsName() {
        let store = SessionColorStore(defaults: defaults)

        store.setColor(.purple, for: session("first", named: Self.sessionName))

        XCTAssertEqual(store.color(for: session("second", named: Self.sessionName)), .purple)
    }

    func testClearingASessionsColorKeepsAnotherWithTheSameNameColored() {
        let store = SessionColorStore(defaults: defaults)
        let first = session("first", named: Self.sessionName)
        let second = session("second", named: Self.sessionName)
        store.setColor(.purple, for: first)
        store.setColor(.green, for: second)

        store.setColor(nil, for: first)

        XCTAssertEqual(SessionColorStore(defaults: defaults).color(for: second), .green)
    }

    func testASessionsOwnColorWinsOverOneSharedByName() {
        let store = SessionColorStore(defaults: defaults)
        let first = session("first", named: Self.sessionName)
        store.setColor(.purple, for: first)

        store.setColor(.green, for: session("second", named: Self.sessionName))

        XCTAssertEqual(store.color(for: first), .purple)
    }

    func testPickingDefaultClearsTheColorForGood() {
        let store = SessionColorStore(defaults: defaults)
        let session = session("first", named: Self.sessionName)
        store.setColor(.purple, for: session)

        store.setColor(nil, for: session)

        XCTAssertNil(SessionColorStore(defaults: defaults).color(for: session))
    }

    func testAnUnknownStoredColorIsIgnored() {
        let session = session("first")
        defaults.set(["id:\(session.id)": "chartreuse"], forKey: SessionColorStore.defaultsKey)

        XCTAssertNil(SessionColorStore(defaults: defaults).color(for: session))
    }

    func testAPickTurnsTheSpriteToThatColorsHue() throws {
        let store = SessionColorStore(defaults: defaults)
        let session = session("first")

        store.setColor(.purple, for: session)

        let rotation = try XCTUnwrap(store.spriteHueRotation(for: session))
        XCTAssertEqual(rotation.degrees, Self.claudeToPurpleDegrees, accuracy: Self.hueToleranceDegrees)
    }

    func testASessionWithoutAPickKeepsItsSpritesOwnColors() {
        XCTAssertNil(SessionColorStore(defaults: defaults).spriteHueRotation(for: session("first")))
    }
}
