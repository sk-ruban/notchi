import XCTest
@testable import notchi

@MainActor
final class SessionPetStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "SessionPetStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testSessionHasNoPickedPetUntilOneIsPicked() {
        let session = SessionData(sessionId: "fresh", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(SessionPetStore(defaults: defaults).pet(for: session))
    }

    func testPickedPetSurvivesANewStoreAndANewSessionWithTheSameName() {
        let first = SessionData(sessionId: "first-run", provider: .claude, cwd: "/tmp/project")
        first.updateClaudeSessionName("billing-fix")
        SessionPetStore(defaults: defaults).setPet(.frog, for: first)

        let restarted = SessionData(sessionId: "second-run", provider: .claude, cwd: "/tmp/other")
        restarted.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(SessionPetStore(defaults: defaults).pet(for: restarted), .frog)
    }

    func testPickedPetStaysWithItsConversationThroughARename() {
        let store = SessionPetStore(defaults: defaults)
        let picked = SessionData(sessionId: "picked", provider: .claude, cwd: "/tmp/project")
        let neighbor = SessionData(sessionId: "neighbor", provider: .claude, cwd: "/tmp/project")
        store.setPet(.ghost, for: picked)

        picked.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(SessionPetStore(defaults: defaults).pet(for: picked), .ghost)
        XCTAssertNil(store.pet(for: neighbor))
    }

    func testPetPickedForAFolderBeforeStillAppliesToItsUnnamedSessions() {
        defaults.set(["dir:/tmp/project": "frog"], forKey: SessionPetStore.defaultsKey)
        let store = SessionPetStore(defaults: defaults)
        let unnamed = SessionData(sessionId: "unnamed", provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(store.pet(for: unnamed), .frog)

        store.setPet(nil, for: unnamed)

        XCTAssertNil(SessionPetStore(defaults: defaults).pet(for: unnamed))
    }

    func testPickingDefaultClearsThePet() {
        let store = SessionPetStore(defaults: defaults)
        let session = SessionData(sessionId: "cleared", provider: .claude, cwd: "/tmp/project")
        store.setPet(.ghost, for: session)

        store.setPet(nil, for: session)

        XCTAssertNil(store.pet(for: session))
        XCTAssertNil(SessionPetStore(defaults: defaults).pet(for: session))
    }

    func testUnknownStoredPetIsIgnored() {
        defaults.set(["dir:/tmp/project": "dragon"], forKey: SessionPetStore.defaultsKey)
        let session = SessionData(sessionId: "legacy", provider: .claude, cwd: "/tmp/project")

        XCTAssertNil(SessionPetStore(defaults: defaults).pet(for: session))
    }

    // A folder can hold a Claude and a Codex session; "own" must not turn the Codex one into a Claude.
    func testPickingItsOwnMascotIsNotTiedToOneProvider() {
        let store = SessionPetStore(defaults: defaults)
        let claude = SessionData(sessionId: "claude", provider: .claude, cwd: "/tmp/project")
        let codex = SessionData(sessionId: "codex", provider: .codex, cwd: "/tmp/project")
        store.setPet(.own, for: claude)
        store.setPet(.own, for: codex)

        XCTAssertEqual(store.pet(for: claude)?.spriteFamily(for: claude.provider), .claude)
        XCTAssertEqual(store.pet(for: codex)?.spriteFamily(for: codex.provider), .codex)
    }

    func testOwnMascotIsNamedAfterTheProvider() {
        XCTAssertEqual(SessionPet.own.displayName(for: .claude), "Claude")
        XCTAssertEqual(SessionPet.own.displayName(for: .devin), "Devin")
    }
}
