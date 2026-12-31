import Security
import XCTest
@testable import notchi

/// Uses a real keychain file of its own, because what these check is how macOS treats an item another app saved.
final class KeychainAccessTests: XCTestCase {
    private static let keychainPassword = "test-password"
    private static let otherAppsToken = "saved-by-another-app"
    private static let earlierToken = "saved-before"
    private static let newToken = "saved-now"

    private var home: URL!

    /// In the folder macOS keeps login keychains in, because it guards items in keychains elsewhere less strictly.
    private var keychainPath: String {
        home.appendingPathComponent("Library/Keychains/test.keychain-db").path
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("KeychainAccessTests-\(UUID().uuidString)")
        for folder in ["Library/Preferences", "Library/Keychains"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try runSecurityTool("create-keychain", "-p", Self.keychainPassword, keychainPath)
        KeychainManager.keychainPathForTesting = keychainPath
    }

    override func tearDownWithError() throws {
        KeychainManager.keychainPathForTesting = nil
        KeychainManager._resetCredentialResolutionStateForTesting()
        try FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }

    @available(macOS, deprecated: 10.10, message: "Like the setting it checks")
    func testLaunchTurnsPasswordDialogsOff() {
        var canShowDialogs: DarwinBoolean = true

        SecKeychainGetUserInteractionAllowed(&canShowDialogs)

        XCTAssertFalse(canShowDialogs.boolValue)
    }

    // MARK: - Saved by another app, as an Xcode build's items are to a release

    func testReadingATokenAnotherAppSavedThrowsNotAllowed() throws {
        try saveTokenFromAnotherApp()

        XCTAssertThrowsError(try KeychainManager.getDevinCloudToken()) { error in
            XCTAssertEqual(error as? KeychainReadError, .notAllowed)
        }
    }

    func testSavingOverATokenAnotherAppSavedMakesItReadable() throws {
        try saveTokenFromAnotherApp()

        KeychainManager.setDevinCloudToken(Self.newToken)

        XCTAssertEqual(try KeychainManager.getDevinCloudToken(), Self.newToken)
    }

    func testRemovingATokenAnotherAppSavedLeavesNoneSaved() throws {
        try saveTokenFromAnotherApp()

        KeychainManager.setDevinCloudToken(nil)

        XCTAssertNil(try KeychainManager.getDevinCloudToken())
    }

    // MARK: - Saving and removing

    func testSavingOverAReadableTokenUpdatesItsItem() throws {
        // A comment on the item survives an update, but not a replacement, which could lose the token halfway.
        let comment = "still the same item"
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        XCTAssertEqual(SecItemUpdate(tokenQuery() as CFDictionary, [kSecAttrComment: comment] as CFDictionary), errSecSuccess)

        KeychainManager.setDevinCloudToken(Self.newToken)

        var attributes: AnyObject?
        SecItemCopyMatching(tokenQuery().merging([kSecReturnAttributes as String: true]) { $1 } as CFDictionary, &attributes)
        XCTAssertEqual((attributes as? [String: Any])?[kSecAttrComment as String] as? String, comment)
    }

    func testRemovingATokenFromALockedKeychainReportsWhetherItIsGone() throws {
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        try runSecurityTool("lock-keychain", keychainPath)

        let isReportedGone = KeychainManager.setDevinCloudToken(nil)

        try runSecurityTool("unlock-keychain", "-p", Self.keychainPassword, keychainPath)
        XCTAssertEqual(isReportedGone, try KeychainManager.getDevinCloudToken() == nil)
    }

    func testRemovingATokenFromAKeychainThatRefusesChangesIsReportedAsFailed() throws {
        let folder = home.appendingPathComponent("Library/Keychains").path
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: keychainPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }

        XCTAssertFalse(KeychainManager.setDevinCloudToken(nil))
    }

    // MARK: - Locked

    func testReadingFromALockedKeychainThrowsLocked() throws {
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        try runSecurityTool("lock-keychain", keychainPath)

        XCTAssertThrowsError(try KeychainManager.getDevinCloudToken()) { error in
            XCTAssertEqual(error as? KeychainReadError, .locked)
        }
    }

    func testTokenThatWasNeverSavedIsMissingFromALockedKeychainToo() throws {
        try runSecurityTool("lock-keychain", keychainPath)

        XCTAssertNil(try KeychainManager.getDevinCloudToken())
    }

    func testSavingToALockedKeychainKeepsTheEarlierToken() throws {
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        try runSecurityTool("lock-keychain", keychainPath)

        KeychainManager.setDevinCloudToken(Self.newToken)

        try runSecurityTool("unlock-keychain", "-p", Self.keychainPassword, keychainPath)
        XCTAssertEqual(try KeychainManager.getDevinCloudToken(), Self.earlierToken)
    }

    // MARK: - Claude Code's login, which Apple's tool reads

    func testLoginClaudeCodeSavedIsLookedUp() throws {
        try saveClaudeLoginFromTheTool()

        XCTAssertEqual(claudeLoginLookups(), 1)
    }

    // In each of these, the tool would put up a password dialog.
    func testLoginInALockedKeychainIsNotLookedUp() throws {
        try saveClaudeLoginFromTheTool()
        try runSecurityTool("lock-keychain", keychainPath)

        XCTAssertEqual(claudeLoginLookups(), 0)
    }

    func testLoginAnotherAppSavedIsNotLookedUp() {
        saveClaudeLoginFromAnotherApp()

        XCTAssertEqual(claudeLoginLookups(), 0)
    }

    func testLoginAnotherAppSavedIsNotLookedUpOnceClaudeCodeRenewedIt() throws {
        saveClaudeLoginFromAnotherApp()
        try saveClaudeLoginFromTheTool()

        XCTAssertEqual(claudeLoginLookups(), 0)
    }

    func testLoginAnotherAppChangedIsNotLookedUp() throws {
        try saveClaudeLoginFromTheTool()
        let change = [kSecValueData as String: Data("changed".utf8)]
        XCTAssertEqual(SecItemUpdate(claudeLoginQuery() as CFDictionary, change as CFDictionary), errSecSuccess)

        XCTAssertEqual(claudeLoginLookups(), 0)
    }

    func testClaudeCodesLoginIsFoundInALockedKeychain() throws {
        try saveClaudeLoginFromTheTool()
        try runSecurityTool("lock-keychain", keychainPath)

        XCTAssertTrue(KeychainManager.isClaudeLoginSaved())
    }

    func testNoLoginIsFoundWhenClaudeCodeSavedNone() {
        XCTAssertFalse(KeychainManager.isClaudeLoginSaved())
    }

    // MARK: - Helpers

    private func tokenQuery() -> [String: Any] {
        query(service: KeychainManager.notchiService)
    }

    private func claudeLoginQuery() -> [String: Any] {
        query(service: KeychainManager.claudeCredentialsService(forConfigDir: nil))
    }

    private func query(service: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let keychain = LoginKeychain.calls.open(path: keychainPath) {
            query[kSecMatchSearchList as String] = [keychain]
            query[kSecUseKeychain as String] = keychain
        }
        return query
    }

    /// Any app but the tool will do, so this one.
    private func saveClaudeLoginFromAnotherApp() {
        let login = [kSecAttrAccount as String: "someone", kSecValueData as String: Data("login".utf8)] as [String: Any]
        XCTAssertEqual(SecItemAdd(claudeLoginQuery().merging(login) { $1 } as CFDictionary, nil), errSecSuccess)
    }

    /// Claude Code saves and renews its login this way.
    private func saveClaudeLoginFromTheTool() throws {
        try runSecurityTool(
            "add-generic-password", "-U",
            "-s", KeychainManager.claudeCredentialsService(forConfigDir: nil),
            "-a", "someone",
            "-w", "login",
            keychainPath
        )
    }

    /// How often one read of Claude Code's login runs the tool, which is only counted here.
    private func claudeLoginLookups() -> Int {
        var lookups = 0
        KeychainManager._setSecurityCLIReadOverrideForTesting {
            lookups += 1
            return nil
        }
        KeychainManager._setSecurityFrameworkReadOverrideForTesting { nil }
        _ = KeychainManager.getOAuthCredentials()
        return lookups
    }

    private func saveTokenFromAnotherApp() throws {
        try runSecurityTool(
            "add-generic-password",
            "-s", KeychainManager.notchiService,
            "-a", KeychainManager.devinCloudTokenAccount,
            "-w", Self.otherAppsToken,
            keychainPath
        )
    }

    /// With a home folder of its own, so a new keychain isn't added to the user's list.
    private func runSecurityTool(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.environment = ["HOME": home.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "security \(arguments.first ?? "") failed")
    }
}
