enum SettingsScreen: Equatable {
    case general
    case appearance
    case emotionAnalysis
    case claudeAccount(id: String)
    case devinCloud
    case t3Remote
}

enum SettingsBackAction: Equatable {
    case popScreen
    case exitSettings
}

/// What's typed on the T3 Code screen but not used yet, so it's still there after closing the panel to get the rest.
struct T3PairingDraft: Equatable {
    var address = ""
    var code = ""
}

extension SettingsScreen {
    static func backAction(for path: [SettingsScreen]) -> SettingsBackAction {
        path.isEmpty ? .exitSettings : .popScreen
    }

    /// Whether the panel comes back to the screen after closing: it does while the screen waits for a code or key,
    /// which you usually have to close the panel to get.
    static func keepsPlace(for path: [SettingsScreen], isT3Paired: Bool, isDevinConnected: Bool) -> Bool {
        switch path.last {
        case .t3Remote: !isT3Paired
        case .devinCloud: !isDevinConnected
        case .emotionAnalysis: true
        case .general, .appearance, .claudeAccount, nil: false
        }
    }
}
