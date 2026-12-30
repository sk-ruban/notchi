import Foundation

/// The account a Claude Code folder is signed in to.
nonisolated struct ClaudeSignIn: Equatable, Sendable {
    let email: String
    /// One email can belong to several organizations, each with its own limits.
    let organizationId: String?

    private struct SettingsFile: Decodable {
        struct Account: Decodable {
            let emailAddress: String
            var organizationUuid: String?
        }

        let oauthAccount: Account
    }

    init(email: String, organizationId: String?) {
        self.email = email.lowercased()
        self.organizationId = organizationId
    }

    /// Reads it from Claude Code's `.claude.json`; nil when that says no one is signed in.
    init?(settingsFile url: URL) {
        guard let data = try? Data(contentsOf: url),
              let account = try? JSONDecoder().decode(SettingsFile.self, from: data).oauthAccount else { return nil }
        self.init(email: account.emailAddress, organizationId: account.organizationUuid)
    }
}
