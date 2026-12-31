import Foundation
import XCTest
@testable import notchi

@MainActor
final class EmotionAnalysisCredentialsTests: XCTestCase {
    private static let storedKey = "sk-stored"
    private static let savedKey = "sk-saved"

    private var keychainReads: [EmotionAnalysisProvider] = []
    private var keychainWrites: [String?] = []
    private var settingsLoads = 0
    private var currentTime = Date(timeIntervalSince1970: 1_800_000_000)
    private var settingsDirectory: URL!

    override func setUpWithError() throws {
        settingsDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EmotionAnalysisCredentialsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: settingsDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: settingsDirectory)
    }

    func testStoredKeyIsReadFromTheKeychainOnlyOnce() {
        let expectedReadCount = 1
        let credentials = makeCredentials(keychain: { Self.storedKey })

        _ = credentials.apiKey(for: .claude)
        _ = credentials.apiKey(for: .claude)

        XCTAssertEqual(keychainReads.count, expectedReadCount)
    }

    func testMissingKeyIsReadFromTheKeychainOnlyOnce() {
        let expectedReadCount = 1
        let credentials = makeCredentials(keychain: { nil })

        _ = credentials.apiKey(for: .openAI)
        _ = credentials.apiKey(for: .openAI)

        XCTAssertEqual(keychainReads.count, expectedReadCount)
    }

    func testMissIsRetriedOnceTheRetryIntervalPasses() {
        var keychainUnlocked = false
        let credentials = makeCredentials(keychain: { keychainUnlocked ? Self.storedKey : nil })
        XCTAssertNil(credentials.apiKey(for: .claude), "precondition: the locked Keychain misses")

        keychainUnlocked = true
        currentTime += EmotionAnalysisCredentials.missRetryInterval + 1

        XCTAssertEqual(credentials.apiKey(for: .claude), Self.storedKey)
    }

    func testMissIsNotRetriedWithinTheRetryInterval() {
        let expectedReadCount = 1
        let credentials = makeCredentials(keychain: { nil })
        _ = credentials.apiKey(for: .claude)

        currentTime += EmotionAnalysisCredentials.missRetryInterval - 1
        _ = credentials.apiKey(for: .claude)

        XCTAssertEqual(keychainReads.count, expectedReadCount)
    }

    // MARK: - Saved, but macOS won't let notchi read it

    func testKeyMacOSDoesNotLetNotchiReadIsUnreadable() {
        let credentials = makeCredentials(keychain: { throw KeychainReadError.notAllowed })

        XCTAssertTrue(credentials.isKeyUnreadable(for: .claude))
    }

    func testKeyThatWasNeverSavedIsNotUnreadable() {
        let credentials = makeCredentials(keychain: { nil })

        XCTAssertFalse(credentials.isKeyUnreadable(for: .claude))
    }

    func testKeyInALockedKeychainIsNotUnreadable() {
        // Entering it again wouldn't help: a locked Keychain can't save either.
        let credentials = makeCredentials(keychain: { throw KeychainReadError.locked })

        XCTAssertFalse(credentials.isKeyUnreadable(for: .claude))
    }

    func testUnreadableKeyIsReadableOnceItIsSavedAgain() {
        let credentials = makeCredentials(keychain: { throw KeychainReadError.notAllowed })
        XCTAssertTrue(credentials.isKeyUnreadable(for: .claude), "precondition: macOS doesn't let notchi read it")

        credentials.setApiKey(Self.savedKey, for: .claude)

        XCTAssertFalse(credentials.isKeyUnreadable(for: .claude))
    }

    // MARK: - Saving

    func testFailedSaveReportsFailure() {
        let credentials = makeCredentials(keychain: { nil }, keychainAcceptsWrites: false)

        XCTAssertFalse(credentials.setApiKey(Self.savedKey, for: .claude))
    }

    func testSavedKeyIsServedWithoutReadingTheKeychain() {
        let expectedReadCount = 0
        let credentials = makeCredentials(keychain: { Self.storedKey })

        credentials.setApiKey(Self.savedKey, for: .claude)
        _ = credentials.apiKey(for: .claude)

        XCTAssertEqual(keychainReads.count, expectedReadCount)
    }

    func testClearedKeyIsServedAsMissing() {
        let credentials = makeCredentials(keychain: { Self.storedKey })
        _ = credentials.apiKey(for: .claude)

        credentials.setApiKey(nil, for: .claude)

        XCTAssertNil(credentials.apiKey(for: .claude))
    }

    func testSavingAKeyWritesItToTheKeychain() {
        let expectedWrites: [String?] = [Self.savedKey]
        let credentials = makeCredentials(keychain: { nil })

        credentials.setApiKey(Self.savedKey, for: .openAI)

        XCTAssertEqual(keychainWrites, expectedWrites)
    }

    func testFailedSaveServesTheKeyTheKeychainStillHolds() {
        let credentials = makeCredentials(keychain: { Self.storedKey }, keychainAcceptsWrites: false)

        credentials.setApiKey(Self.savedKey, for: .claude)

        XCTAssertEqual(credentials.apiKey(for: .claude), Self.storedKey)
    }

    func testSavingAKeyChangesTheRevision() {
        let expectedRevision = 1
        let credentials = makeCredentials(keychain: { nil })

        credentials.setApiKey(Self.savedKey, for: .claude)

        XCTAssertEqual(credentials.revision, expectedRevision)
    }

    func testUnchangedClaudeSettingsAreLoadedOnlyOnce() throws {
        let expectedLoadCount = 1
        try writeSettings(authToken: "token-one")
        let credentials = makeCredentials(keychain: { nil })

        _ = credentials.claudeSettingsConfig()
        _ = credentials.claudeSettingsConfig()

        XCTAssertEqual(settingsLoads, expectedLoadCount)
    }

    func testChangedClaudeSettingsAreLoadedAgain() throws {
        let expectedAuthToken = "token-replaced"
        try writeSettings(authToken: "token-one")
        let credentials = makeCredentials(keychain: { nil })
        _ = credentials.claudeSettingsConfig()

        try writeSettings(authToken: expectedAuthToken)

        XCTAssertEqual(credentials.claudeSettingsConfig()?.apiKey, expectedAuthToken)
    }

    func testClaudeSettingsCreatedAfterAMissAreLoaded() throws {
        let expectedAuthToken = "token-created"
        let credentials = makeCredentials(keychain: { nil })
        XCTAssertNil(credentials.claudeSettingsConfig(), "precondition: no settings.json yet")

        try writeSettings(authToken: expectedAuthToken)

        XCTAssertEqual(credentials.claudeSettingsConfig()?.apiKey, expectedAuthToken)
    }

    func testChangedTargetOfSymlinkedClaudeSettingsIsLoadedAgain() throws {
        let expectedAuthToken = "token-two"
        let targetURL = settingsDirectory.appendingPathComponent("dotfiles-settings.json")
        try writeSettings(authToken: "token-one", to: targetURL)
        try FileManager.default.createSymbolicLink(at: settingsURL, withDestinationURL: targetURL)
        let credentials = makeCredentials(keychain: { nil })
        _ = credentials.claudeSettingsConfig()

        try writeSettings(authToken: expectedAuthToken, to: targetURL)

        XCTAssertEqual(credentials.claudeSettingsConfig()?.apiKey, expectedAuthToken)
    }

    private var settingsURL: URL {
        settingsDirectory.appendingPathComponent("settings.json")
    }

    private func makeCredentials(
        keychain: @escaping () throws -> String?,
        keychainAcceptsWrites: Bool = true
    ) -> EmotionAnalysisCredentials {
        EmotionAnalysisCredentials(
            readKey: { [unowned self] provider in
                keychainReads.append(provider)
                return try keychain()
            },
            writeKey: { [unowned self] key, _ in
                keychainWrites.append(key)
                return keychainAcceptsWrites
            },
            claudeSettingsURL: { [unowned self] in settingsURL },
            loadClaudeSettings: { [unowned self] url in
                settingsLoads += 1
                return ClaudeSettingsConfig.load(from: url)
            },
            now: { [unowned self] in currentTime }
        )
    }

    private func writeSettings(authToken: String, to url: URL? = nil) throws {
        let data = try JSONSerialization.data(withJSONObject: ["env": ["ANTHROPIC_AUTH_TOKEN": authToken]])
        try data.write(to: url ?? settingsURL)
    }
}
