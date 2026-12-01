import SwiftUI

/// What a session's sprite is drawn as: its provider's own mascot, or one of the rare creatures.
/// A pet is only a look. The session keeps its provider for usage, hooks and the notch slots.
enum SessionPet: String, CaseIterable {
    case own, cat, frog, ghost, octopus

    static let creatures: [SessionPet] = [.cat, .frog, .ghost, .octopus]

    func spriteFamily(for provider: AgentProvider) -> NotchiSpriteFamily {
        switch self {
        case .own: provider.spriteFamily
        case .cat: .cat
        case .frog: .frog
        case .ghost: .ghost
        case .octopus: .octopus
        }
    }

    func displayName(for provider: AgentProvider) -> String {
        switch self {
        case .own: provider.displayName
        case .cat: String(localized: "Cat", comment: "A pet a session's mascot can be drawn as.")
        case .frog: String(localized: "Frog", comment: "A pet a session's mascot can be drawn as.")
        case .ghost: String(localized: "Ghost", comment: "A pet a session's mascot can be drawn as.")
        case .octopus: String(localized: "Octopus", comment: "A pet a session's mascot can be drawn as.")
        }
    }
}

/// How a session is drawn. Every session starts with a random look taken from its key, so it comes back the
/// same after a restart; what someone picks in the Color or Pet menu replaces that half of it.
struct SessionAppearance: Equatable {
    let pet: SessionPet
    let color: ClaudeAccountColor

    /// One session in this many is a rare creature; the rest keep their provider's mascot.
    static let rareCreatureOdds: UInt64 = 10

    /// Orange, Claude's own color, comes up most: weight 4 against 1 for each other color,
    /// so about 44% of sessions are orange and about 11% each of the rest.
    static let colorWeights: [(color: ClaudeAccountColor, weight: UInt64)] =
        ClaudeAccountColor.allCases.map { ($0, $0 == .orange ? 4 : 1) }

    static func weightedColor(roll: UInt64) -> ClaudeAccountColor {
        let total = colorWeights.reduce(0) { $0 + $1.weight }
        var remaining = roll % total
        for entry in colorWeights {
            if remaining < entry.weight { return entry.color }
            remaining -= entry.weight
        }
        return .orange
    }

    static func random(forKey key: String) -> SessionAppearance {
        var random = StableRandom(key: key)
        let color = weightedColor(roll: random.next())
        let isRare = random.next() % rareCreatureOdds == 0
        let creature = SessionPet.creatures[Int(random.next() % UInt64(SessionPet.creatures.count))]
        return SessionAppearance(pet: isRare ? creature : .own, color: color)
    }
}

extension SessionAppearance {
    /// The session's random look, with whatever was picked for it in the Color and Pet menus.
    init(session: SessionData, colors: SessionColorStore = .shared, pets: SessionPetStore = .shared) {
        let random = Self.random(forKey: SessionColorStore.key(for: session))
        self.init(pet: pets.pet(for: session) ?? random.pet, color: colors.color(for: session) ?? random.color)
    }

    /// The session's state in its pet's sprite sheets. `SessionData.state` keeps the provider's own family.
    func spriteState(for session: SessionData) -> NotchiState {
        var state = session.state
        state.spriteFamily = pet.spriteFamily(for: session.provider)
        return state
    }

    func spriteHueRotation(for session: SessionData) -> Angle {
        color.spriteHueRotation(from: pet.spriteFamily(for: session.provider))
    }
}

/// The same numbers for the same key on every launch, which `hashValue` and the system generator can't give.
struct StableRandom {
    private var state: UInt64

    init(key: String) {
        // FNV-1a over the key's UTF-8 bytes.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        state = hash
    }

    /// SplitMix64. Similar keys share most of their FNV hash's low bits, so it is mixed before any are used.
    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
