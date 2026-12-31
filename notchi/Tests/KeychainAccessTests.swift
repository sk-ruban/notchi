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

    private var keychainPath: String {
        home.appendingPathComponent("test.keychain-db").path
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        home = FileManager.default.temporaryDirectory.appendingPathComponent("KeychainAccessTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("Library/Preferences"),
            withIntermediateDirectories: true
        )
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

    // MARK: - Locked

    func testReadingFromALockedKeychainThrowsLocked() throws {
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        try runSecurityTool("lock-keychain", keychainPath)

        XCTAssertThrowsError(try KeychainManager.getDevinCloudToken()) { error in
            XCTAssertEqual(error as? KeychainReadError, .locked)
        }
    }

    func testSavingToALockedKeychainKeepsTheEarlierToken() throws {
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        try runSecurityTool("lock-keychain", keychainPath)

        KeychainManager.setDevinCloudToken(Self.newToken)

        try runSecurityTool("unlock-keychain", "-p", Self.keychainPassword, keychainPath)
        XCTAssertEqual(try KeychainManager.getDevinCloudToken(), Self.earlierToken)
    }

    func testClaudeCodesLoginIsNotLookedUpInALockedKeychain() throws {
        // Apple's tool, which looks it up, would ask for the keychain's password.
        var lookups = 0
        KeychainManager._setSecurityCLIReadOverrideForTesting {
            lookups += 1
            return nil
        }
        KeychainManager._setSecurityFrameworkReadOverrideForTesting { nil }
        try runSecurityTool("lock-keychain", keychainPath)

        _ = KeychainManager.getOAuthCredentials()

        XCTAssertEqual(lookups, 0)
    }

    func testClaudeCodesLoginIsFoundInALockedKeychain() throws {
        try runSecurityTool(
            "add-generic-password",
            "-s", KeychainManager.claudeCredentialsService(forConfigDir: nil),
            "-a", "someone",
            "-w", "login",
            keychainPath
        )
        try runSecurityTool("lock-keychain", keychainPath)

        XCTAssertTrue(KeychainManager.isClaudeLoginSaved())
    }

    func testNoLoginIsFoundWhenClaudeCodeSavedNone() {
        XCTAssertFalse(KeychainManager.isClaudeLoginSaved())
    }

    func testWaitingForALockedKeychainEndsOnceTheTokenIsReadable() async throws {
        let timeToNoticeTheLock: Duration = .milliseconds(100)
        KeychainManager.setDevinCloudToken(Self.earlierToken)
        try runSecurityTool("lock-keychain", keychainPath)
        let read = Task {
            await KeychainManager.waitUntilUnlocked(checkingEvery: .milliseconds(10))
            return try KeychainManager.getDevinCloudToken()
        }
        try await Task.sleep(for: timeToNoticeTheLock)

        try runSecurityTool("unlock-keychain", "-p", Self.keychainPassword, keychainPath)

        let token = try await read.value
        XCTAssertEqual(token, Self.earlierToken)
    }

    // MARK: - Helpers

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
