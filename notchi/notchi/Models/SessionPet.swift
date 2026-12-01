import SwiftUI

/// What a session's sprite is drawn as: its provider's own mascot, or one of the four creatures.
/// A pet is only a look. The session keeps its provider for usage, hooks and the notch slots.
enum SessionPet: String, CaseIterable {
    case own, cat, frog, ghost, octopus

    static let creatures: [SessionPet] = [.cat, .frog, .ghost, .octopus]

    /// The palette color closest to the creature's own drawing (the cat is orange, the frog green…).
    /// A creature never gets it at random, so a rare creature always shows up recolored.
    var nativeColor: ClaudeAccountColor? {
        guard self != .own else { return nil }
        let base = spriteFamily(for: .claude).baseHueDegrees
        func distance(_ color: ClaudeAccountColor) -> Double {
            let gap = abs(color.hueDegrees - base).truncatingRemainder(dividingBy: 360)
            return min(gap, 360 - gap)
        }
        return ClaudeAccountColor.allCases.min { distance($0) < distance($1) }
    }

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

    /// One session in this many is a creature, each of the four as likely as the others. The rest, 80%,
    /// keep their provider's mascot.
    static let creatureOdds: UInt64 = 5

    /// A session that keeps its own mascot is mostly orange, Claude's own color: weight 35 against 3 for
    /// each other color, so 70% of them are orange and 6% each of the rest.
    static let ownColorWeights: [(color: ClaudeAccountColor, weight: UInt64)] =
        ClaudeAccountColor.allCases.map { ($0, $0 == .orange ? 35 : 3) }

    static func ownColor(roll: UInt64) -> ClaudeAccountColor {
        let total = ownColorWeights.reduce(0) { $0 + $1.weight }
        var remaining = roll % total
        for entry in ownColorWeights {
            if remaining < entry.weight { return entry.color }
            remaining -= entry.weight
        }
        return .orange
    }

    static func random(forKey key: String) -> SessionAppearance {
        var random = StableRandom(key: key)
        // The pet is drawn first: the odds of each color depend on it.
        guard random.next() % creatureOdds == 0 else {
            return SessionAppearance(pet: .own, color: ownColor(roll: random.next()))
        }
        let creature = SessionPet.creatures[Int(random.next() % UInt64(SessionPet.creatures.count))]
        // A creature takes any of the other five colors evenly, never the one it's already drawn in.
        let colors = ClaudeAccountColor.allCases.filter { $0 != creature.nativeColor }
        return SessionAppearance(pet: creature, color: colors[Int(random.next() % UInt64(colors.count))])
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
