import AppKit
import os.log

nonisolated private let logger = Logger(subsystem: "com.ruban.notchi", category: "AppIconService")

/// Shows the app icon picked in Settings. Mac apps can't have alternate icons, so this gives Notchi's own bundle a
/// custom one, as pasting an icon into Finder's Get Info does. It goes beside the signed contents, so the signature
/// stays valid. An actor, because two changes at once can leave the app with a folder icon.
actor AppIconService {
    static let shared = AppIconService()

    private let appPath: String

    /// Asks macOS instead of looking for the icon's file, which Xcode leaves behind when it signs the custom icon away.
    private var hasCustomIcon: Bool {
        guard let app = MDItemCreate(nil, appPath as CFString) else { return false }
        return MDItemCopyAttribute(app, kMDItemFSHasCustomIcon) as? Bool ?? false
    }

    init(appPath: String = Bundle.main.bundlePath) {
        self.appPath = appPath
    }

    /// For every launch, because an update replaces the whole app and a custom icon goes with it. Anything still there
    /// stays as it is, even an icon someone pasted in Finder.
    func restore(_ icon: AppIcon) {
        guard icon != .builtIn, !hasCustomIcon else { return }
        apply(icon)
    }

    /// Returns whether macOS changed the icon, which it can't for an app in a read-only place.
    @discardableResult
    func apply(_ icon: AppIcon) -> Bool {
        let image = icon == .builtIn ? nil : NSImage(named: icon.assetName)
        let isApplied = NSWorkspace.shared.setIcon(image, forFile: appPath)
        if !isApplied {
            logger.error("Failed to set the \(icon.rawValue, privacy: .public) app icon")
        }
        return isApplied
    }
}
