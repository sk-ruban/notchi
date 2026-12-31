import CryptoKit
import Foundation
import Security

/// Why a saved item can't be read. Reading one that was never saved isn't an error.
nonisolated enum KeychainReadError: Error, Equatable {
    /// The keychain is locked or doesn't answer, so it can be read again later.
    case locked
    /// An app macOS doesn't take for this one saved it, like an Xcode build for a release. Only saving it again helps.
    case notAllowed
}

struct ClaudeOAuthCredentials: Equatable {
    let accessToken: String
    let expiresAt: Date?
    let scopes: Set<String>
}

// Claude credential reads wait on /usr/bin/security for up to 2 s, so usage services call them
// from background executors instead of the project's MainActor default.
nonisolated enum KeychainManager {
    private static let claudeCodeService = "Claude Code-credentials"
    private static let configDirHashLength = 8
    // Neither can read what the other saved, because macOS takes an Xcode build and a release for different apps.
    #if DEBUG
    static let notchiService = "com.ruban.notchi.debug"
    #else
    static let notchiService = "com.ruban.notchi"
    #endif
    private static let anthropicApiKeyAccount = "anthropicApiKey"
    private static let openAIApiKeyAccount = "openAIApiKey"
    static let devinCloudTokenAccount = "devinCloudToken"
    private static let t3RemotePairingAccount = "t3RemotePairing"
    private static let recentCredentialCacheTTL: TimeInterval = 5
    private static let securityCLIBackoffInterval: TimeInterval = 60
    private static let securityCLITimeout: TimeInterval = 2
    /// How long to wait before reading from a locked keychain again. Nothing tells when it's unlocked.
    static let lockedRetryInterval: Duration = .seconds(30)
    private static let credentialReadLock = NSLock()
    private nonisolated(unsafe) static var recentCredentialCacheEntries: [String: ClaudeCredentialCacheEntry] = [:]
    private nonisolated(unsafe) static var lastSecurityCLIFailureAt: [String: Date] = [:]
    /// Bumped per login by `forgetCredentialReads`, so a read still running then can't store what it found.
    private nonisolated(unsafe) static var credentialReadGenerations: [String: UInt64] = [:]

    private struct ClaudeCredentialCacheEntry {
        let credentials: ClaudeOAuthCredentials
        let resolvedAt: Date
    }

    #if DEBUG
    /// A keychain file to use instead of the user's own.
    nonisolated(unsafe) static var keychainPathForTesting: String?
    private nonisolated(unsafe) static var taskSecurityCLIReadOverride: (() -> [String: Any]?)?
    private nonisolated(unsafe) static var taskSecurityFrameworkReadOverride: (() -> [String: Any]?)?
    private nonisolated(unsafe) static var taskNowOverride: (() -> Date)?
    #endif

    /// The keychain item Claude Code keeps an account's login in. Like Claude Code, this hashes the
    /// `CLAUDE_CONFIG_DIR` value as set apart from NFC normalization, so a trailing slash names another
    /// login; unset or empty is the default account.
    static func claudeCredentialsService(forConfigDir configDir: String?) -> String {
        guard let configDir, !configDir.isEmpty else { return claudeCodeService }
        let digest = SHA256.hash(data: Data(configDir.precomposedStringWithCanonicalMapping.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(claudeCodeService)-\(hex.prefix(configDirHashLength))"
    }

    /// Leaves caching to the caller, which first checks the login wasn't reloaded during the read.
    static func refreshAccessTokenSilently(service: String = claudeCodeService) -> String? {
        getOAuthCredentials(service: service)?.accessToken
    }

    // MARK: - Login Keychain

    /// Whether the keychain that new items are saved in is locked, so nothing can be saved.
    static var isLocked: Bool {
        LoginKeychain.calls.isLocked(keychain)
    }

    /// Nil for the user's own.
    private static var keychain: SecKeychain? {
        #if DEBUG
        keychainPathForTesting.flatMap(LoginKeychain.calls.open)
        #else
        nil
        #endif
    }

    // MARK: - Anthropic API Key

    static func getAnthropicApiKey() throws(KeychainReadError) -> String? {
        try readString(account: anthropicApiKeyAccount)
    }

    /// Returns whether the Keychain accepted the change.
    @discardableResult
    static func setAnthropicApiKey(_ key: String?) -> Bool {
        if let key, !key.isEmpty {
            return saveString(key, account: anthropicApiKeyAccount)
        }
        return deleteItem(account: anthropicApiKeyAccount)
    }

    static func getOpenAIApiKey() throws(KeychainReadError) -> String? {
        try readString(account: openAIApiKeyAccount)
    }

    /// Returns whether the Keychain accepted the change.
    @discardableResult
    static func setOpenAIApiKey(_ key: String?) -> Bool {
        if let key, !key.isEmpty {
            return saveString(key, account: openAIApiKeyAccount)
        }
        return deleteItem(account: openAIApiKeyAccount)
    }

    // MARK: - Devin Cloud Token

    static func getDevinCloudToken() throws(KeychainReadError) -> String? {
        try readString(account: devinCloudTokenAccount)
    }

    /// Returns whether the Keychain accepted the change.
    @discardableResult
    static func setDevinCloudToken(_ token: String?) -> Bool {
        if let token, !token.isEmpty {
            return saveString(token, account: devinCloudTokenAccount)
        }
        return deleteItem(account: devinCloudTokenAccount)
    }

    // MARK: - T3 Code Pairing

    static func getT3RemotePairing() throws(KeychainReadError) -> T3RemotePairing? {
        try readString(account: t3RemotePairingAccount)
            .flatMap { try? JSONDecoder().decode(T3RemotePairing.self, from: Data($0.utf8)) }
    }

    /// Returns whether the Keychain accepted the change.
    @discardableResult
    static func setT3RemotePairing(_ pairing: T3RemotePairing?) -> Bool {
        guard let pairing else {
            return deleteItem(account: t3RemotePairingAccount)
        }
        guard let data = try? JSONEncoder().encode(pairing) else { return false }
        return saveString(String(decoding: data, as: UTF8.self), account: t3RemotePairingAccount)
    }

    // MARK: - Cached OAuth Token

    // Kept in memory, because a fresh launch re-reads Claude Code's own item through /usr/bin/security.
    private static let cachedTokenLock = NSLock()
    private nonisolated(unsafe) static var cachedTokens: [String: String] = [:]

    static func getCachedOAuthToken(service: String = claudeCodeService) -> String? {
        cachedTokenLock.withLock { cachedTokens[service] }
    }

    static func cacheOAuthToken(_ token: String, service: String = claudeCodeService) {
        cachedTokenLock.withLock { cachedTokens[service] = token }
    }

    static func clearCachedOAuthToken(service: String = claudeCodeService) {
        cachedTokenLock.withLock { cachedTokens[service] = nil }
    }

    // MARK: - Claude Code Credentials

    /// Whether Claude Code has a login saved, even one that can't be read right now.
    static func isClaudeLoginSaved(service: String = claudeCodeService) -> Bool {
        do {
            return try findItem(itemQuery(service: service)) != nil
        } catch {
            // The keychain doesn't answer, so there may be one.
            return true
        }
    }

    /// Whether the CLI would put up a password dialog of its own to read the login.
    private static func wouldSecurityCLIAsk(service: String) -> Bool {
        guard let item = try? findItem(itemQuery(service: service)) else { return false }
        return LoginKeychain.calls.isInLockedKeychain(item) || !LoginKeychain.calls.isReadableBySecurityCLI(item)
    }

    static func getOAuthCredentials(service: String = claudeCodeService) -> ClaudeOAuthCredentials? {
        let now = currentDate()
        if let cached = recentCredentialCache(for: service, at: now) {
            return cached.credentials
        }
        let generation = credentialReadLock.withLock { credentialReadGenerations[service, default: 0] }

        // Primary: /usr/bin/security CLI, which Claude Code saves its login with and so may read it.
        if shouldAttemptSecurityCLI(service: service, at: now), !wouldSecurityCLIAsk(service: service) {
            if let json = readClaudeCodeKeychainViaCLI(service: service),
               let credentials = decodeClaudeOAuthCredentials(from: json) {
                cacheRecentCredential(credentials, for: service, at: now, generation: generation)
                clearSecurityCLIBackoff(service: service, generation: generation)
                return credentials
            }
            recordSecurityCLIFailure(service: service, at: now, generation: generation)
        }

        // Fallback: Security.framework, which works if the user once allowed notchi to read the login.
        guard let json = readClaudeCodeKeychain(service: service),
              let credentials = decodeClaudeOAuthCredentials(from: json) else {
            return nil
        }
        cacheRecentCredential(credentials, for: service, at: now, generation: generation)
        return credentials
    }

    private static func readClaudeCodeKeychainViaCLI(service: String) -> [String: Any]? {
        #if DEBUG
        if let override = taskSecurityCLIReadOverride {
            return override()
        }
        #endif

        let data = runProcessWithTimeout(
            executablePath: LoginKeychain.securityCLIPath,
            arguments: ["find-generic-password", "-s", service, "-w"],
            commandTimeout: securityCLITimeout
        )
        guard let data, !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    private static func readClaudeCodeKeychain(service: String) -> [String: Any]? {
        #if DEBUG
        if let override = taskSecurityFrameworkReadOverride {
            return override()
        }
        #endif

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess,
              let data = result as? Data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        return json
    }

    private static func recentCredentialCache(for service: String, at now: Date) -> ClaudeCredentialCacheEntry? {
        credentialReadLock.lock()
        defer { credentialReadLock.unlock() }

        guard let entry = recentCredentialCacheEntries[service] else {
            return nil
        }

        guard now.timeIntervalSince(entry.resolvedAt) <= recentCredentialCacheTTL else {
            recentCredentialCacheEntries[service] = nil
            return nil
        }

        return entry
    }

    private static func cacheRecentCredential(
        _ credentials: ClaudeOAuthCredentials,
        for service: String,
        at now: Date,
        generation: UInt64
    ) {
        credentialReadLock.lock()
        if credentialReadGenerations[service, default: 0] == generation {
            recentCredentialCacheEntries[service] = ClaudeCredentialCacheEntry(
                credentials: credentials,
                resolvedAt: now
            )
        }
        credentialReadLock.unlock()
    }

    // Per login, so one account's missing item doesn't skip the prompt-free CLI read for the others.
    private static func shouldAttemptSecurityCLI(service: String, at now: Date) -> Bool {
        credentialReadLock.lock()
        defer { credentialReadLock.unlock() }

        guard let lastFailure = lastSecurityCLIFailureAt[service] else {
            return true
        }

        if now.timeIntervalSince(lastFailure) >= securityCLIBackoffInterval {
            lastSecurityCLIFailureAt[service] = nil
            return true
        }

        return false
    }

    private static func recordSecurityCLIFailure(service: String, at now: Date, generation: UInt64) {
        credentialReadLock.lock()
        if credentialReadGenerations[service, default: 0] == generation {
            lastSecurityCLIFailureAt[service] = now
        }
        credentialReadLock.unlock()
    }

    private static func clearSecurityCLIBackoff(service: String, generation: UInt64) {
        credentialReadLock.lock()
        if credentialReadGenerations[service, default: 0] == generation {
            lastSecurityCLIFailureAt[service] = nil
        }
        credentialReadLock.unlock()
    }

    /// Makes the next read ask Claude Code's item again. After a login switch, the credentials read
    /// moments ago are the old account's, and a read that failed while logged out would skip the CLI.
    static func forgetCredentialReads(service: String = claudeCodeService) {
        credentialReadLock.lock()
        recentCredentialCacheEntries[service] = nil
        lastSecurityCLIFailureAt[service] = nil
        credentialReadGenerations[service, default: 0] &+= 1
        credentialReadLock.unlock()
    }

    private static func currentDate() -> Date {
        #if DEBUG
        if let override = taskNowOverride {
            return override()
        }
        #endif
        return Date()
    }

    #if DEBUG
    static func _setSecurityCLIReadOverrideForTesting(_ override: (() -> [String: Any]?)?) {
        taskSecurityCLIReadOverride = override
    }

    static func _setSecurityFrameworkReadOverrideForTesting(_ override: (() -> [String: Any]?)?) {
        taskSecurityFrameworkReadOverride = override
    }

    static func _setNowOverrideForTesting(_ override: (() -> Date)?) {
        taskNowOverride = override
    }

    nonisolated(unsafe) static var keychainWritesForTesting = 0

    static func _resetCredentialResolutionStateForTesting() {
        keychainWritesForTesting = 0
        cachedTokenLock.withLock { cachedTokens = [:] }
        credentialReadLock.lock()
        recentCredentialCacheEntries = [:]
        lastSecurityCLIFailureAt = [:]
        credentialReadGenerations = [:]
        credentialReadLock.unlock()
        taskSecurityCLIReadOverride = nil
        taskSecurityFrameworkReadOverride = nil
        taskNowOverride = nil
    }
    #endif

    static func decodeClaudeOAuthCredentials(from json: [String: Any]) -> ClaudeOAuthCredentials? {
        guard let oauth = json["claudeAiOauth"] as? [String: Any],
              let rawToken = oauth["accessToken"] as? String else {
            return nil
        }

        let accessToken = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessToken.isEmpty else {
            return nil
        }

        return ClaudeOAuthCredentials(
            accessToken: accessToken,
            expiresAt: parseExpiresAt(from: oauth["expiresAt"] ?? oauth["expires_at"]),
            scopes: parseScopes(from: oauth["scopes"])
        )
    }

    private static func parseScopes(from rawValue: Any?) -> Set<String> {
        if let scopes = rawValue as? [String] {
            return Set(scopes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        }

        if let scopeString = rawValue as? String {
            let separators = CharacterSet(charactersIn: ", ")
            let scopes = scopeString
                .components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return Set(scopes)
        }

        return []
    }

    private static func parseExpiresAt(from rawValue: Any?) -> Date? {
        switch rawValue {
        case let date as Date:
            return date
        case let number as NSNumber:
            return parseEpoch(number.doubleValue)
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let epoch = Double(trimmed) {
                return parseEpoch(epoch)
            }
            return ISO8601Timestamps.date(from: trimmed)
        default:
            return nil
        }
    }

    private static func parseEpoch(_ value: Double) -> Date {
        let seconds = value > 1_000_000_000_000 ? value / 1000.0 : value
        return Date(timeIntervalSince1970: seconds)
    }

    // MARK: - Generic Keychain Helpers

    private static func itemQuery(service: String = notchiService, account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        query[kSecAttrAccount as String] = account
        if let keychain {
            query[kSecMatchSearchList as String] = [keychain]
            query[kSecUseKeychain as String] = keychain
        }
        return query
    }

    /// Nil when none is saved. Finding an item needs no permission and works in a locked keychain, unlike reading it.
    private static func findItem(_ query: [String: Any]) throws(KeychainReadError) -> SecKeychainItem? {
        var query = query
        query[kSecReturnRef as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess: return (item as! SecKeychainItem)
        case errSecItemNotFound: return nil
        default: throw .locked
        }
    }

    private static func readString(account: String) throws(KeychainReadError) -> String? {
        var query = itemQuery(account: account)
        guard let item = try findItem(query) else { return nil }
        guard !LoginKeychain.calls.isInLockedKeychain(item) else { throw .locked }

        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            throw .notAllowed
        }
        return String(data: data, encoding: .utf8)
    }

    private static func saveString(_ value: String, account: String) -> Bool {
        #if DEBUG
        keychainWritesForTesting += 1
        #endif
        let query = itemQuery(account: account)
        let value = [kSecValueData as String: Data(value.utf8)]
        do {
            if try readString(account: account) != nil {
                return SecItemUpdate(query as CFDictionary, value as CFDictionary) == errSecSuccess
            }
        } catch .notAllowed {
            // An update would keep letting in only the app that saved it, so replace it instead.
            guard deleteItem(account: account) else { return false }
        } catch {
            return false
        }
        return SecItemAdd(query.merging(value) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    /// Returns whether nothing is saved any more.
    private static func deleteItem(account: String) -> Bool {
        do {
            guard let item = try findItem(itemQuery(account: account)) else { return true }
            return LoginKeychain.calls.delete(item)
        } catch {
            return false
        }
    }
}
