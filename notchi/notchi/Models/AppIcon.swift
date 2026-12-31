import Foundation

nonisolated enum AppIcon: String, CaseIterable, Identifiable {
    case purple
    case green
    case classic

    /// The one Notchi ships with, AppIcon.icon, which macOS also draws dark, tinted and clear.
    static let builtIn = AppIcon.purple

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .purple: String(localized: "Purple")
        case .green: String(localized: "Green")
        case .classic: String(localized: "Classic")
        }
    }

    var assetName: String {
        switch self {
        case .purple: "AppIconPurple"
        case .green: "AppIconGreen"
        case .classic: "AppIconClassic"
        }
    }

    static func resolve(_ rawValue: String?) -> AppIcon {
        rawValue.flatMap(Self.init(rawValue:)) ?? .builtIn
    }
}
