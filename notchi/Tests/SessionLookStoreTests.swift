import XCTest
@testable import notchi

@MainActor
final class SessionLookStoreTests: XCTestCase {
    // Session ids whose looks were worked out with a separate Python copy of the draw, see SessionAppearanceTests.
    private let blackCatId = "65b13336-f724-4429-a066-352ec570dc40"
    private let blueFrogId = "864f56af-b4f0-4e97-90e3-a39567c0cb3a"
    private let orangeClaudeId = "46f5432d-6d1c-4107-a7ef-14bc558622a8"
    private let whiteCatId = "0fb702bb-a4e4-4002-b57e-70565a34ade2"
    private let blackCat = SessionAppearance(pet: .cat, color: .orange, coat: .black)
    private let blueFrog = SessionAppearance(pet: .frog, color: .blue, coat: .colored)
    private let day: TimeInterval = 24 * 60 * 60

    private var defaults: UserDefaults!
    private var suiteName: String!
    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "SessionLookStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    /// A new store over the same defaults, as after a restart.
    private func store() -> SessionLookStore {
        SessionLookStore(defaults: defaults, now: { [unowned self] in self.clock })
    }

    /// A Claude session whose name has been read from disk.
    private func readSession(_ id: String, name: String? = nil, cwd: String = "/tmp/project") -> SessionData {
        let session = SessionData(sessionId: id, provider: .claude, cwd: cwd)
        session.updateClaudeSessionName(name)
        return session
    }

    private func savedKeys() throws -> Set<String> {
        guard let data = defaults.data(forKey: SessionLookStore.defaultsKey) else { return [] }
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return Set(saved.keys)
    }

    /// Saves looks the way an earlier run would have, last seen now.
    private func seed(_ looks: [String: [String: String]]) throws {
        let entries = looks.mapValues { look -> [String: Any] in
            var entry: [String: Any] = look
            entry["lastSeen"] = clock.timeIntervalSinceReferenceDate
            return entry
        }
        defaults.set(try JSONSerialization.data(withJSONObject: entries), forKey: SessionLookStore.defaultsKey)
    }

    // MARK: - Drawn once, then remembered

    func testFirstLookIsDrawnFromTheSessionIdAndSavedUnderIt() throws {
        let session = readSession(blackCatId)

        XCTAssertEqual(store().look(for: session), blackCat)
        XCTAssertEqual(try savedKeys(), ["id:\(blackCatId)"])
    }

    // A later version can change the odds; a conversation keeps the look it already has.
    func testSavedLookWinsOverANewDraw() throws {
        try seed(["id:\(blackCatId)": ["pet": "ghost", "color": "pink", "coat": "whiteOrange"]])

        XCTAssertEqual(store().look(for: readSession(blackCatId)), SessionAppearance(pet: .ghost, color: .pink, coat: .whiteOrange))
    }

    func testUnnamedSessionsInTheSameFolderGetTheirOwnLooks() {
        let store = store()
        let first = readSession(orangeClaudeId)
        let second = readSession(blackCatId)

        XCTAssertEqual(store.look(for: first), SessionAppearance(pet: .own, color: .orange, coat: .colored))
        XCTAssertEqual(store.look(for: second), blackCat)
    }

    func testRenamingKeepsTheLook() {
        let store = store()
        let session = readSession(blueFrogId)
        XCTAssertEqual(store.look(for: session), blueFrog)

        session.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(store.look(for: session), blueFrog)
        XCTAssertEqual(self.store().look(for: session), blueFrog)
    }

    // MARK: - Found by name

    func testNamedConversationReopenedUnderANewIdGetsItsLook() {
        _ = store().look(for: readSession(blackCatId, name: "billing-fix"))

        let reopened = readSession(blueFrogId, name: "billing-fix", cwd: "/tmp/other")

        XCTAssertEqual(store().look(for: reopened), blackCat)
        XCTAssertNotEqual(SessionAppearance.random(forKey: blueFrogId), blackCat)
    }

    // The look it got by name is saved under its own id, so neither a rename nor a restart takes it away.
    func testLookFoundByNameStaysThroughARenameAndARestart() {
        _ = store().look(for: readSession(blackCatId, name: "billing-fix"))
        let reopened = readSession(blueFrogId, name: "billing-fix")
        _ = store().look(for: reopened)

        reopened.updateClaudeSessionName("billing-fix-2")

        XCTAssertEqual(store().look(for: reopened), blackCat)
    }

    // The name is read from disk a moment after the session shows up; the look waits for it before it's saved.
    func testNameReadJustAfterTheSessionShowsUpStillFindsItsLook() throws {
        let store = store()
        _ = store.look(for: readSession(blackCatId, name: "billing-fix"))
        let reopened = SessionData(sessionId: blueFrogId, provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(store.look(for: reopened), blueFrog)
        XCTAssertFalse(try savedKeys().contains("id:\(blueFrogId)"))

        reopened.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(store.look(for: reopened), blackCat)
        XCTAssertTrue(try savedKeys().contains("id:\(blueFrogId)"))
    }

    // Taking a name another conversation used keeps the session's own look, and the name now brings that one back.
    func testTakingANameKeepsTheLookAndPassesItOnToTheNextConversationWithThatName() {
        let store = store()
        _ = store.look(for: readSession(blackCatId, name: "billing-fix"))
        let current = readSession(blueFrogId)
        _ = store.look(for: current)

        current.updateClaudeSessionName("billing-fix")

        XCTAssertEqual(store.look(for: current), blueFrog)
        XCTAssertEqual(self.store().look(for: readSession(whiteCatId, name: "billing-fix")), blueFrog)
    }

    func testSessionsSharingANameDoNotRewriteTheirLooksOnEveryRedraw() {
        let store = store()
        let first = readSession(blackCatId, name: "billing-fix")
        let second = readSession(blueFrogId)
        _ = store.look(for: first)
        _ = store.look(for: second)
        second.updateClaudeSessionName("billing-fix")
        _ = store.look(for: second)
        let saved = defaults.data(forKey: SessionLookStore.defaultsKey)

        for _ in 0..<3 {
            XCTAssertEqual(store.look(for: first), blackCat)
            XCTAssertEqual(store.look(for: second), blueFrog)
        }

        XCTAssertEqual(defaults.data(forKey: SessionLookStore.defaultsKey), saved)
    }

    // Codex and Devin sessions have no name to wait for.
    func testCodexSessionIsSavedRightAway() throws {
        _ = store().look(for: SessionData(sessionId: "codex-thread", provider: .codex, cwd: "/tmp/project"))

        XCTAssertEqual(try savedKeys(), ["id:codex-thread"])
    }

    // MARK: - Staying small

    func testLooksUnseenFor60DaysAreDropped() throws {
        _ = store().look(for: readSession(blackCatId))

        clock += 59 * day
        _ = store()
        XCTAssertEqual(try savedKeys(), ["id:\(blackCatId)"])

        clock += 2 * day
        _ = store()
        XCTAssertEqual(try savedKeys(), [])
    }

    func testLookSeenAgainIsKeptAnother60Days() throws {
        let session = readSession(blackCatId)
        _ = store().look(for: session)

        clock += 30 * day
        _ = store().look(for: session)
        clock += 45 * day
        _ = store()

        XCTAssertEqual(try savedKeys(), ["id:\(blackCatId)"])
    }

    func testRedrawsWithinADayDoNotRewriteDefaults() {
        let store = store()
        let session = readSession(blackCatId)
        _ = store.look(for: session)
        let saved = defaults.data(forKey: SessionLookStore.defaultsKey)

        clock += 23 * 60 * 60
        _ = store.look(for: session)
        XCTAssertEqual(defaults.data(forKey: SessionLookStore.defaultsKey), saved)

        clock += 2 * 60 * 60
        _ = store.look(for: session)
        XCTAssertNotEqual(defaults.data(forKey: SessionLookStore.defaultsKey), saved)
    }

    func testUnknownSavedValueDropsOnlyThatLook() throws {
        try seed([
            "id:\(blackCatId)": ["pet": "ghost", "color": "pink", "coat": "whiteOrange"],
            "id:\(blueFrogId)": ["pet": "dragon", "color": "pink", "coat": "colored"],
        ])
        let store = store()

        XCTAssertEqual(store.look(for: readSession(blackCatId)), SessionAppearance(pet: .ghost, color: .pink, coat: .whiteOrange))
        XCTAssertEqual(store.look(for: readSession(blueFrogId)), blueFrog)
    }
}
