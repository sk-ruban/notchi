import Foundation

/// The keys a session's look and its Color and Pet picks are saved under.
enum SessionLookKey {
    /// The conversation itself: its Claude Code (or Codex, Devin) session id.
    static func id(for session: SessionData) -> String {
        "id:\(session.rawSessionId)"
    }

    /// The conversation's Claude Code name (`/rename`, `claude -n`), so one reopened under a new id finds what
    /// it had.
    static func name(for session: SessionData) -> String? {
        session.claudeSessionName.map { "name:\($0)" }
    }

    /// Where a pick is saved: the conversation, and its name when it has one.
    static func picks(for session: SessionData) -> [String] {
        [id(for: session)] + [name(for: session)].compactMap { $0 }
    }

    /// Where a pick is looked up, best match first. Picks made before they followed the conversation were
    /// saved under the name, else the folder, so an unnamed session still finds its folder's.
    static func pickLookup(for session: SessionData) -> [String] {
        picks(for: session) + (session.claudeSessionName == nil ? ["dir:\(session.cwd)"] : [])
    }
}

/// The random look each conversation got the first time notchi saw it, so its pet never changes shape.
/// The look is drawn from the session id and saved under it; a named conversation also saves it under its
/// name, so one reopened under a new id gets the same pet back. A rename keeps the look, and so does a
/// change to the odds in a later version. Picks from the Color and Pet menus still win, see `SessionAppearance`.
@MainActor
final class SessionLookStore {
    static let shared = SessionLookStore()
    static let defaultsKey = "sessionLooks"
    /// A look nobody has seen for this long is dropped the next time the store loads.
    static let retention: TimeInterval = 60 * 24 * 60 * 60
    /// Seeing a look again rewrites its last-seen date only once that date is this old, so redraws don't write.
    static let refreshInterval: TimeInterval = 24 * 60 * 60

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    /// Raw values rather than the enums, so a value this version doesn't know drops one look, not all of them.
    private nonisolated struct Saved: Codable {
        var pet: String
        var color: String
        var coat: String
        var lastSeen: Date
    }

    private let defaults: UserDefaults
    private let now: () -> Date
    private var looks: [String: (look: SessionAppearance, lastSeen: Date)]
    /// The name each session id last saved its look under in this run. A name goes to the conversation that
    /// most recently took it, once, so two live sessions sharing a name don't trade it on every redraw.
    private var savedNames: [String: String] = [:]

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        let stored = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: Saved].self, from: $0) } ?? [:]
        let cutoff = now().addingTimeInterval(-Self.retention)
        looks = stored.compactMapValues { saved in
            guard saved.lastSeen >= cutoff,
                  let pet = SessionPet(rawValue: saved.pet),
                  let color = ClaudeAccountColor(rawValue: saved.color),
                  let coat = CatCoat(rawValue: saved.coat) else { return nil }
            return (SessionAppearance(pet: pet, color: color, coat: coat), saved.lastSeen)
        }
        if looks.count != stored.count {
            save()
        }
    }

    /// The look saved for the conversation, else for its name, else a new one drawn from its session id.
    /// A Claude session's name is read from disk just after it shows up; until then a named conversation
    /// reopened under a new id looks like a new one, so its look is shown but not saved yet.
    func look(for session: SessionData) -> SessionAppearance {
        let idKey = SessionLookKey.id(for: session)
        let nameKey = SessionLookKey.name(for: session)
        let look = looks[idKey]?.look
            ?? nameKey.flatMap { looks[$0]?.look }
            ?? SessionAppearance.random(forKey: session.rawSessionId)
        guard session.provider != .claude || session.hasReadClaudeSessionName else { return look }

        var changed = remember(look, under: idKey)
        if let nameKey {
            let tookName = savedNames.updateValue(nameKey, forKey: idKey) != nameKey
            changed = remember(look, under: nameKey, replacingAnother: tookName) || changed
        }
        if changed {
            save()
        }
        return look
    }

    /// Saves `look` under `key` if nothing is there (or something else is and `replacingAnother`), or refreshes
    /// the date it was last seen. Returns whether anything changed.
    private func remember(_ look: SessionAppearance, under key: String, replacingAnother: Bool = false) -> Bool {
        let date = now()
        if let saved = looks[key], saved.look == look || !replacingAnother {
            guard date.timeIntervalSince(saved.lastSeen) >= Self.refreshInterval else { return false }
            looks[key]?.lastSeen = date
            return true
        }
        looks[key] = (look, date)
        return true
    }

    private func save() {
        let saved = looks.mapValues { look, lastSeen in
            Saved(pet: look.pet.rawValue, color: look.color.rawValue, coat: look.coat.rawValue, lastSeen: lastSeen)
        }
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.defaultsKey)
    }
}
