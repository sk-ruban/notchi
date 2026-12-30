import XCTest
@testable import notchi

final class T3RemoteClaudeAccountTests: XCTestCase {
    private static let localKey = "/Users/me/.claude"
    private static let otherLocalKey = "/Users/me/.claude-personal"
    private static let work = ClaudeSignIn(email: "me@work.example", organizationId: "org-work")
    private static let workFolder = "/Users/me/.claude"
    private static let personalFolder = "/Users/me/.claude-personal"

    func testAccountSignedInToOnBothMacsIsMatchedToThisMacs() {
        let expectedAccounts = [T3RemoteClaudeAccount(
            agentIds: ["claudeAgent"], name: "Claude Work", folders: [Self.workFolder], localAccountKey: Self.localKey
        )]
        let agent = makeAgent("claudeAgent", name: "Claude Work", email: "Me@Work.example", organization: "org-work", folder: Self.workFolder)

        XCTAssertEqual(T3RemoteClaudeAccount.accounts(of: [agent], signIns: [Self.localKey: Self.work]), expectedAccounts)
    }

    func testAccountOfAnotherOrganizationIsNotMatchedByItsEmail() {
        let agent = makeAgent("claudeAgent", email: "me@work.example", organization: "org-other")

        XCTAssertEqual(localKeys(of: [agent], signIns: [Self.localKey: Self.work]), [nil])
    }

    func testAccountWhoseOrganizationIsNotToldIsMatchedByTheOnlyAccountWithItsEmail() {
        let agent = makeAgent("claudeAgent", email: "me@work.example")
        let personal = ClaudeSignIn(email: "me@home.example", organizationId: "org-home")

        XCTAssertEqual(
            localKeys(of: [agent], signIns: [Self.localKey: Self.work, Self.otherLocalKey: personal]),
            [Self.localKey]
        )
    }

    func testAccountWhoseOrganizationIsNotToldIsNotMatchedWhenTwoHaveItsEmail() {
        let agent = makeAgent("claudeAgent", email: "me@work.example")
        let secondOrganization = ClaudeSignIn(email: "me@work.example", organizationId: "org-2")

        XCTAssertEqual(
            localKeys(of: [agent], signIns: [Self.localKey: Self.work, Self.otherLocalKey: secondOrganization]),
            [nil]
        )
    }

    func testAccountWhoseOrganizationIsNotToldDoesNotTakeOneThatIsAlreadyMatched() {
        let untold = makeAgent("claudeAgent_personal", email: "me@work.example", folder: Self.personalFolder)
        let told = makeAgent("claudeAgent", email: "me@work.example", organization: "org-work", folder: Self.workFolder)

        XCTAssertEqual(localKeys(of: [untold, told], signIns: [Self.localKey: Self.work]), [nil, Self.localKey])
    }

    func testAccountWhoseOrganizationIsNotToldDoesNotGetTheOneThatIsLeft() {
        // It could just as well be a second folder signed in to the first one.
        let untold = makeAgent("claudeAgent_second", email: "me@work.example", folder: Self.personalFolder)
        let told = makeAgent("claudeAgent", email: "me@work.example", organization: "org-work", folder: Self.workFolder)
        let secondOrganization = ClaudeSignIn(email: "me@work.example", organizationId: "org-2")

        XCTAssertEqual(
            localKeys(of: [told, untold], signIns: [Self.localKey: Self.work, Self.otherLocalKey: secondOrganization]),
            [Self.localKey, nil]
        )
    }

    func testAccountWhoseOrganizationOnlyOneAgentTellsIsNotMatchedByItsEmail() {
        let agents = [
            makeAgent("claudeAgent", email: "me@work.example", folder: Self.workFolder),
            makeAgent("claudeAgent_fast", email: "me@work.example", organization: "org-other", folder: Self.workFolder),
        ]

        XCTAssertEqual(localKeys(of: agents, signIns: [Self.localKey: Self.work]), [nil])
    }

    func testAgentsThatShareAFolderAreOneAccount() {
        let expectedAccounts = [T3RemoteClaudeAccount(agentIds: ["claudeAgent", "claudeAgent_fast"], folders: [Self.workFolder])]
        // T3 Code only tells the organization of the one with "Show in Usage" on.
        let agents = [
            makeAgent("claudeAgent", email: "me@work.example", organization: "org-work", folder: Self.workFolder),
            makeAgent("claudeAgent_fast", email: "me@work.example", folder: Self.workFolder),
        ]

        XCTAssertEqual(T3RemoteClaudeAccount.accounts(of: agents, signIns: [:]), expectedAccounts)
    }

    func testFoldersSignedInToTheSameAccountAreOneAccount() {
        let expectedAccounts = [T3RemoteClaudeAccount(
            agentIds: ["claudeAgent", "claudeAgent_personal"], folders: [Self.workFolder, Self.personalFolder]
        )]
        let agents = [
            makeAgent("claudeAgent", email: "me@work.example", organization: "org-work", folder: Self.workFolder),
            makeAgent("claudeAgent_personal", email: "me@work.example", organization: "org-work", folder: Self.personalFolder),
        ]

        XCTAssertEqual(T3RemoteClaudeAccount.accounts(of: agents, signIns: [:]), expectedAccounts)
    }

    func testOnlyClaudeAgentsThatAreOnAreAccounts() {
        let agents = [
            makeAgent("claudeAgent_old", isEnabled: false),
            makeAgent("codex", driver: "codex"),
            makeAgent("claudeAgent"),
        ]

        XCTAssertEqual(T3RemoteClaudeAccount.accounts(of: agents, signIns: [:]).map(\.agentIds), [["claudeAgent"]])
    }

    // MARK: - Sign-ins

    func testSignInIsReadFromClaudeCodesSettings() throws {
        let file = try settingsFile(#"{"numStartups": 7, "oauthAccount": {"emailAddress": "Me@Work.example", "organizationUuid": "org-work"}}"#)

        XCTAssertEqual(ClaudeSignIn(settingsFile: file), Self.work)
    }

    func testSettingsWithoutAnAccountAreNoSignIn() throws {
        let file = try settingsFile(#"{"numStartups": 7}"#)

        XCTAssertNil(ClaudeSignIn(settingsFile: file))
    }

    // MARK: - Helpers

    private func localKeys(of agents: [T3RemoteAgent], signIns: [String: ClaudeSignIn]) -> [String?] {
        T3RemoteClaudeAccount.accounts(of: agents, signIns: signIns).map(\.localAccountKey)
    }

    private func makeAgent(
        _ id: String,
        driver: String = "claudeAgent",
        isEnabled: Bool = true,
        name: String? = nil,
        email: String? = nil,
        organization: String? = nil,
        folder: String? = nil
    ) -> T3RemoteAgent {
        T3RemoteAgent(
            instanceId: id,
            driver: driver,
            enabled: isEnabled,
            displayName: name,
            auth: .init(email: email, workspaceId: organization),
            continuation: folder.map { .init(groupKey: "claude:home:\($0)") }
        )
    }

    private func settingsFile(_ contents: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeSignIn-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try Data(contents.utf8).write(to: file)
        return file
    }
}
