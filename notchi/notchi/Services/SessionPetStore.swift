import Observation
import SwiftUI

/// The pet someone picks for a session in place of its random one. Picks are keyed like session colors, so
/// they follow a named session across restarts.
@MainActor
@Observable
final class SessionPetStore {
    static let shared = SessionPetStore()
    static let defaultsKey = "sessionPets"

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var pets: [String: SessionPet]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        pets = stored.compactMapValues(SessionPet.init(rawValue:))
    }

    func pet(for session: SessionData) -> SessionPet? {
        pets[SessionColorStore.key(for: session)]
    }

    func setPet(_ pet: SessionPet?, for session: SessionData) {
        pets[SessionColorStore.key(for: session)] = pet
        defaults.set(pets.mapValues(\.rawValue), forKey: Self.defaultsKey)
    }
}

/// The "Pet" submenu shown next to "Color" when right-clicking a session's row or sprite.
struct SessionPetMenu: View {
    let session: SessionData
    var store: SessionPetStore = .shared

    var body: some View {
        Menu(String(localized: "Pet", comment: "Menu for choosing which creature a session's mascot is drawn as.")) {
            Toggle(isOn: selection(nil)) {
                Text(String(localized: "Default"))
            }
            Divider()
            ForEach([.own] + SessionPet.creatures, id: \.self) { pet in
                Toggle(isOn: selection(pet)) {
                    Text(pet.displayName(for: session.provider))
                }
            }
        }
    }

    private func selection(_ pet: SessionPet?) -> Binding<Bool> {
        Binding(
            get: { store.pet(for: session) == pet },
            set: { isOn in
                if isOn { store.setPet(pet, for: session) }
            }
        )
    }
}
