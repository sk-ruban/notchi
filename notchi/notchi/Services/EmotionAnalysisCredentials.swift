import Foundation

/// Remembers the emotion analysis API keys and Claude Code's settings.json fallback, so a prompt or
/// a settings screen doesn't read the Keychain or the file every time.
@MainActor
@Observable
final class EmotionAnalysisCredentials {
    static let shared = EmotionAnalysisCredentials()

    private enum StoredKey: Equatable {
        case value(String)
        /// The user cleared the key, so it is not read again.
        case cleared
        /// Without an error, none is saved.
        case missing(KeychainReadError?, checkedAt: Date)
    }

    private struct SettingsFileSignature: Equatable {
        let path: String
        let size: UInt64?
        let modifiedAt: Date?
    }

    /// Changes whenever a key is saved, so screens showing whether one is set can refresh.
    private(set) var revision = 0
    @ObservationIgnored private var storedKeys: [EmotionAnalysisProvider: StoredKey] = [:]
    @ObservationIgnored private var claudeSettings: (signature: SettingsFileSignature, config: ClaudeSettingsConfig?)?
    @ObservationIgnored private let readKey: (EmotionAnalysisProvider) throws(KeychainReadError) -> String?
    @ObservationIgnored private let writeKey: (String?, EmotionAnalysisProvider) -> Bool
    @ObservationIgnored private let claudeSettingsURL: () -> URL
    @ObservationIgnored private let loadClaudeSettings: (URL) -> ClaudeSettingsConfig?
    @ObservationIgnored private let now: () -> Date

    // A miss can be a locked Keychain, so it is read again after this long.
    static let missRetryInterval: TimeInterval = 5 * 60

    init(
        readKey: @escaping (EmotionAnalysisProvider) throws(KeychainReadError) -> String? = { (provider) throws(KeychainReadError) in
            switch provider {
            case .claude:
                try KeychainManager.getAnthropicApiKey()
            case .openAI:
                try KeychainManager.getOpenAIApiKey()
            }
        },
        writeKey: @escaping (String?, EmotionAnalysisProvider) -> Bool = { key, provider in
            switch provider {
            case .claude:
                KeychainManager.setAnthropicApiKey(key)
            case .openAI:
                KeychainManager.setOpenAIApiKey(key)
            }
        },
        claudeSettingsURL: @escaping () -> URL = { ClaudeConfigDirectoryResolver.resolve().settingsURL },
        loadClaudeSettings: @escaping (URL) -> ClaudeSettingsConfig? = { ClaudeSettingsConfig.load(from: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.readKey = readKey
        self.writeKey = writeKey
        self.claudeSettingsURL = claudeSettingsURL
        self.loadClaudeSettings = loadClaudeSettings
        self.now = now
    }

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    func apiKey(for provider: EmotionAnalysisProvider) -> String? {
        switch storedKeys[provider] {
        case .value(let key):
            return key
        case .cleared:
            return nil
        case .missing(_, let checkedAt) where now().timeIntervalSince(checkedAt) < Self.missRetryInterval:
            return nil
        case .missing, nil:
            break
        }

        do {
            let key = try readKey(provider)
            storedKeys[provider] = key.map(StoredKey.value) ?? .missing(nil, checkedAt: now())
            return key
        } catch {
            storedKeys[provider] = .missing(error, checkedAt: now())
            return nil
        }
    }

    /// Why the saved key can't be read; nil when it can, or when none is saved.
    func readError(for provider: EmotionAnalysisProvider) -> KeychainReadError? {
        _ = apiKey(for: provider)
        guard case .missing(let error, _) = storedKeys[provider] else { return nil }
        return error
    }

    /// Returns false when the Keychain write failed.
    @discardableResult
    func setApiKey(_ key: String?, for provider: EmotionAnalysisProvider) -> Bool {
        let didWrite = writeKey(key, provider)
        if !didWrite {
            // Forget the cached key so the next read reports what the Keychain actually holds.
            storedKeys[provider] = nil
        } else if let key, !key.isEmpty {
            storedKeys[provider] = .value(key)
        } else {
            storedKeys[provider] = .cleared
        }
        revision += 1
        return didWrite
    }

    /// Re-reads settings.json only when its size or modification time changed since the last read.
    func claudeSettingsConfig() -> ClaudeSettingsConfig? {
        let url = claudeSettingsURL()
        let signature = Self.signature(of: url)
        if let claudeSettings, claudeSettings.signature == signature {
            return claudeSettings.config
        }

        let config = loadClaudeSettings(url)
        claudeSettings = (signature, config)
        return config
    }

    private static func signature(of url: URL) -> SettingsFileSignature {
        // A symlink's own attributes don't change when its target (often a dotfiles checkout) is edited.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        return SettingsFileSignature(
            path: url.path,
            size: attributes?[.size] as? UInt64,
            modifiedAt: attributes?[.modificationDate] as? Date
        )
    }
}
