import Security

/// What notchi needs from macOS that only the older keychain calls offer. They're reached through a protocol,
/// because Apple deprecated them without a replacement and calling them directly warns.
nonisolated protocol LoginKeychainCalls {
    /// For the whole app, and the only setting that works: the login keychain ignores `kSecUseAuthenticationUI`.
    static func turnOffPasswordDialogs()
    /// Asks without a dialog. A nil keychain is the login keychain.
    static func isLocked(_ keychain: SecKeychain?) -> Bool
    static func open(path: String) -> SecKeychain?
}

nonisolated enum LoginKeychain: LoginKeychainCalls {
    static let calls: any LoginKeychainCalls.Type = LoginKeychain.self

    @available(macOS, deprecated: 10.10)
    static func turnOffPasswordDialogs() {
        SecKeychainSetUserInteractionAllowed(false)
    }

    @available(macOS, deprecated: 10.10)
    static func isLocked(_ keychain: SecKeychain?) -> Bool {
        var status = SecKeychainStatus()
        guard SecKeychainGetStatus(keychain, &status) == errSecSuccess else { return false }
        return status & kSecUnlockStateStatus == 0
    }

    @available(macOS, deprecated: 10.10)
    static func open(path: String) -> SecKeychain? {
        var keychain: SecKeychain?
        SecKeychainOpen(path, &keychain)
        return keychain
    }
}
