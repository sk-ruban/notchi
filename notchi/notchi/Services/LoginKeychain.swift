import Foundation
import Security

/// What notchi needs from macOS that only the older keychain calls offer. They're reached through a protocol,
/// because Apple deprecated them without a replacement and calling them directly warns.
nonisolated protocol LoginKeychainCalls {
    /// For the whole app, and the only setting that works: the login keychain ignores `kSecUseAuthenticationUI`.
    static func turnOffPasswordDialogs()
    /// Answers without a dialog. A nil keychain is the one new items are saved in.
    static func isLocked(_ keychain: SecKeychain?) -> Bool
    static func isInLockedKeychain(_ item: SecKeychainItem) -> Bool
    /// Whether `/usr/bin/security` may read the item in an unlocked keychain without macOS asking the user.
    static func isReadableBySecurityCLI(_ item: SecKeychainItem) -> Bool
    /// Deletes an item no matter which app saved it. `SecItemDelete` refuses one from an app with another file name.
    static func delete(_ item: SecKeychainItem) -> Bool
    static func open(path: String) -> SecKeychain?
}

nonisolated enum LoginKeychain: LoginKeychainCalls {
    static let calls: any LoginKeychainCalls.Type = LoginKeychain.self
    static let securityCLIPath = "/usr/bin/security"

    // Security.framework only names this one in a private header.
    private static let signersAuthorization = "ACLAuthorizationPartitionID" as CFString
    private static let signersKey = "Partitions"
    private static let securityCLISigner = "apple-tool:"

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
    static func isInLockedKeychain(_ item: SecKeychainItem) -> Bool {
        var keychain: SecKeychain?
        guard SecKeychainItemCopyKeychain(item, &keychain) == errSecSuccess, let keychain else { return false }
        return isLocked(keychain)
    }

    /// macOS wants a reader in both of the item's lists, the apps and who signed them. A list that can't be
    /// read counts as allowing it, because Claude Code saves its login with the CLI.
    @available(macOS, deprecated: 10.10)
    static func isReadableBySecurityCLI(_ item: SecKeychainItem) -> Bool {
        var access: SecAccess?
        guard SecKeychainItemCopyAccess(item, &access) == errSecSuccess, let access else { return true }
        let readers = entries(of: access, for: kSecACLAuthorizationDecrypt)
        let signers = entries(of: access, for: signersAuthorization).compactMap { signerNames(fromHex: $0.description) }
        // Without a list of apps, any may read it.
        return (readers.isEmpty || readers.contains { $0.apps?.contains(securityCLIPath) ?? true })
            && (signers.isEmpty || signers.contains { $0.contains(securityCLISigner) })
    }

    @available(macOS, deprecated: 10.10)
    static func delete(_ item: SecKeychainItem) -> Bool {
        SecKeychainItemDelete(item) == errSecSuccess
    }

    @available(macOS, deprecated: 10.10)
    static func open(path: String) -> SecKeychain? {
        var keychain: SecKeychain?
        SecKeychainOpen(path, &keychain)
        return keychain
    }

    @available(macOS, deprecated: 10.10)
    private static func entries(of access: SecAccess, for authorization: CFString) -> [(apps: [String]?, description: String)] {
        let list = SecAccessCopyMatchingACLList(access, authorization) as? [SecACL] ?? []
        return list.compactMap { entry in
            var apps: CFArray?
            var description: CFString?
            var prompt = SecKeychainPromptSelector()
            guard SecACLCopyContents(entry, &apps, &description, &prompt) == errSecSuccess else { return nil }
            return ((apps as? [SecTrustedApplication])?.compactMap(path), description as String? ?? "")
        }
    }

    @available(macOS, deprecated: 10.10)
    private static func path(of app: SecTrustedApplication) -> String? {
        var data: CFData?
        guard SecTrustedApplicationCopyData(app, &data) == errSecSuccess, let data = data as Data? else { return nil }
        return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// macOS keeps the signers as a property list, written out in hex.
    private static func signerNames(fromHex hex: String) -> [String]? {
        let digits = Array(hex)
        let bytes = stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
        let list = try? PropertyListSerialization.propertyList(from: Data(bytes), format: nil) as? [String: [String]]
        return list?[signersKey]
    }
}
