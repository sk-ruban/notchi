import AppKit

/// Tells whether a full-screen app covers a display, either in its own full-screen Space or, as many games
/// do, by hiding the menu bar on the desktop.
enum FullScreenDetector {
    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let fullScreenSpaceType = 4
    // The only entry's identifier when "Displays have separate Spaces" is off.
    private static let sharedDisplayIdentifier = "Main"
    private static let menuBarHidingOptions: [NSApplication.PresentationOptions] = [.hideMenuBar, .autoHideMenuBar]

    static func isFullScreenAppShowing(on screen: NSScreen) -> Bool {
        if let displayUUID = screen.displayUUID,
           isFullScreenSpace(displayUUID: displayUUID, managedDisplaySpaces: managedDisplaySpaces()) {
            return true
        }
        return screen == NSScreen.main
            && hidesMenuBar(NSApplication.shared.currentSystemPresentationOptions)
    }

    static func isFullScreenSpace(displayUUID: String, managedDisplaySpaces: [[String: Any]]) -> Bool {
        let display = managedDisplaySpaces.first { $0["Display Identifier"] as? String == displayUUID }
            ?? managedDisplaySpaces.first { $0["Display Identifier"] as? String == sharedDisplayIdentifier }
        let currentSpace = display?["Current Space"] as? [String: Any]
        return currentSpace?["type"] as? Int == fullScreenSpaceType
    }

    static func hidesMenuBar(_ options: NSApplication.PresentationOptions) -> Bool {
        menuBarHidingOptions.contains { options.contains($0) }
    }

    // No public API reports another app's full-screen Space. Looked up at runtime so a macOS release
    // without these symbols leaves the notch visible instead of failing to launch.
    private static func managedDisplaySpaces() -> [[String: Any]] {
        guard let mainConnectionID, let copyManagedDisplaySpaces else { return [] }
        return copyManagedDisplaySpaces(mainConnectionID())?.takeRetainedValue() as? [[String: Any]] ?? []
    }

    private static let mainConnectionID = symbol("CGSMainConnectionID", as: MainConnectionID.self)
    private static let copyManagedDisplaySpaces = symbol(
        "CGSCopyManagedDisplaySpaces",
        as: CopyManagedDisplaySpaces.self
    )

    private static func symbol<Function>(_ name: String, as type: Function.Type) -> Function? {
        let defaultSearchHandle = UnsafeMutableRawPointer(bitPattern: -2)
        return dlsym(defaultSearchHandle, name).map { unsafeBitCast($0, to: type) }
    }
}

private extension NSScreen {
    var displayUUID: String? {
        guard let displayID = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
