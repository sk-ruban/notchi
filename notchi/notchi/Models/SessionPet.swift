import SwiftUI

/// What a session's sprite is drawn as: its provider's own mascot, or one of the four creatures.
/// A pet is only a look. The session keeps its provider for usage, hooks and the notch slots.
enum SessionPet: String, CaseIterable {
    case own, cat, frog, ghost, octopus

    static let creatures: [SessionPet] = [.cat, .frog, .ghost, .octopus]

    /// The palette color closest to the creature's own drawing (the orange cat, the green frog…). A creature
    /// that is tinted never gets it at random, so it always shows up recolored; the cat's white and black
    /// coats are its other way to look different.
    var nativeColor: ClaudeAccountColor? {
        guard self != .own, let base = spriteFamily(for: .claude).baseHueDegrees else { return nil }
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

/// A cat's coat. White with orange patches and black are their own sprite sheets in fixed colors, never tinted;
/// a colored cat is the orange drawing tinted with the session's color.
enum CatCoat: String, CaseIterable {
    case whiteOrange, black, colored

    /// Out of twenty cats, nine are white with orange patches, nine black and two colored.
    static let weights: [(coat: CatCoat, weight: UInt64)] = [(.whiteOrange, 9), (.black, 9), (.colored, 2)]

    static func coat(roll: UInt64) -> CatCoat {
        weighted(weights.map { ($0.coat, $0.weight) }, roll: roll) ?? .colored
    }

    var spriteFamily: NotchiSpriteFamily {
        switch self {
        case .whiteOrange: .catWhite
        case .black: .catBlack
        case .colored: .cat
        }
    }
}

/// How a session is drawn. Every conversation gets a random look the first time it's seen, drawn from its
/// session id and remembered by `SessionLookStore`; what someone picks in the Color or Pet menu replaces that
/// half of it.
struct SessionAppearance: Equatable {
    let pet: SessionPet
    let color: ClaudeAccountColor
    /// Only shows when the pet is a cat. Every look carries one, so a cat picked later in the Pet menu has its coat.
    let coat: CatCoat

    init(pet: SessionPet, color: ClaudeAccountColor, coat: CatCoat = .colored) {
        self.pet = pet
        self.color = color
        self.coat = coat
    }

    /// Half the sessions are a creature, each of the four as likely as the others (12.5% each). The other
    /// half keep their provider's mascot.
    static let creaturesPerTen: UInt64 = 5

    /// A session that keeps its own mascot is mostly orange, Claude's own color: weight 35 against 3 for
    /// each other color, so 70% of them are orange and 6% each of the rest.
    static let ownColorWeights: [(color: ClaudeAccountColor, weight: UInt64)] =
        ClaudeAccountColor.allCases.map { ($0, $0 == .orange ? 35 : 3) }

    /// The color a white or black cat's row shows: the white cat's patches are orange, and it's Claude's own.
    static let fixedCoatColor = ClaudeAccountColor.orange

    static func ownColor(roll: UInt64) -> ClaudeAccountColor {
        weighted(ownColorWeights.map { ($0.color, $0.weight) }, roll: roll) ?? .orange
    }

    static func random(forKey key: String) -> SessionAppearance {
        var random = StableRandom(key: key)
        // The pet is drawn first and the coat second: the odds of each color depend on both.
        let isCreature = random.next() % 10 < creaturesPerTen
        let pet = isCreature ? SessionPet.creatures[Int(random.next() % UInt64(SessionPet.creatures.count))] : .own
        let coat = CatCoat.coat(roll: random.next())
        switch pet {
        case .own:
            return SessionAppearance(pet: .own, color: ownColor(roll: random.next()), coat: coat)
        case .cat where coat != .colored:
            return SessionAppearance(pet: .cat, color: fixedCoatColor, coat: coat)
        default:
            // A creature takes any of the other five colors evenly, never the one it's already drawn in.
            let colors = ClaudeAccountColor.allCases.filter { $0 != pet.nativeColor }
            return SessionAppearance(pet: pet, color: colors[Int(random.next() % UInt64(colors.count))], coat: coat)
        }
    }
}

extension SessionAppearance {
    /// The session's remembered look, with whatever was picked for it in the Color and Pet menus. A cat picked
    /// in the Pet menu wears the coat of the session's look. A picked color has to show on the sprite, so it
    /// turns a white or black cat into the colored one.
    init(
        session: SessionData,
        colors: SessionColorStore = .shared,
        pets: SessionPetStore = .shared,
        looks: SessionLookStore = .shared
    ) {
        let look = looks.look(for: session)
        let pickedColor = colors.color(for: session)
        self.init(
            pet: pets.pet(for: session) ?? look.pet,
            color: pickedColor ?? look.color,
            coat: pickedColor == nil ? look.coat : .colored
        )
    }

    func spriteFamily(for provider: AgentProvider) -> NotchiSpriteFamily {
        pet == .cat ? coat.spriteFamily : pet.spriteFamily(for: provider)
    }

    /// The session's state in its pet's sprite sheets. `SessionData.state` keeps the provider's own family.
    func spriteState(for session: SessionData) -> NotchiState {
        var state = session.state
        state.spriteFamily = spriteFamily(for: session.provider)
        return state
    }

    /// Nil for a white or black cat, which is never tinted.
    func spriteHueRotation(for session: SessionData) -> Angle? {
        color.spriteHueRotation(from: spriteFamily(for: session.provider))
    }
}

/// The entry `roll` lands on when each takes a share of the rolls as large as its weight.
private func weighted<Value>(_ entries: [(Value, UInt64)], roll: UInt64) -> Value? {
    var remaining = roll % entries.reduce(0) { $0 + $1.1 }
    for (value, weight) in entries {
        if remaining < weight { return value }
        remaining -= weight
    }
    return nil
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
