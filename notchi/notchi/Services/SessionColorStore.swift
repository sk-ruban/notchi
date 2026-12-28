import Foundation
import Observation
import SwiftUI

/// The color someone picks for a session, so its sprite and row stay recognizable when several run at once.
/// A pick is saved under the session itself, which keeps it when it's resumed and never shares it with another
/// session in the same folder. It's also saved under the session's Claude Code name (`/rename`, `claude -n`),
/// for a new session that starts under the same one.
@MainActor
@Observable
final class SessionColorStore {
    static let shared = SessionColorStore()

    static let defaultsKey = "sessionColors"

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    @ObservationIgnored private let defaults: UserDefaults
    private var colors: [String: SessionColor]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        colors = stored.compactMapValues(SessionColor.init(rawValue:))
    }

    func color(for session: SessionData) -> SessionColor? {
        Self.keys(for: session).lazy.compactMap { self.colors[$0] }.first
    }

    func setColor(_ color: SessionColor?, for session: SessionData) {
        for key in Self.keys(for: session) {
            colors[key] = color
        }
        defaults.set(colors.mapValues(\.rawValue), forKey: Self.defaultsKey)
    }

    /// The picked color, else the agent's own.
    func accentColor(for session: SessionData) -> Color {
        color(for: session)?.color ?? session.provider.accentColor
    }

    /// The sprite tint for a session, or nil when it keeps the family's own colors.
    func spriteHueRotation(for session: SessionData) -> Angle? {
        color(for: session)?.spriteHueRotation(from: session.state.spriteFamily)
    }

    /// The session's own key comes first, so it wins over a color shared by name.
    private static func keys(for session: SessionData) -> [String] {
        ["id:\(session.id)"] + (session.claudeSessionName.map { ["name:\($0)"] } ?? [])
    }
}
