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
        return hidesMenuBar(NSApplication.shared.currentSystemPresentationOptions)
            && isShowingFrontmostApp(on: screen)
    }

    /// The display is the one holding the center of the app's largest window, so a window still animating
    /// to full size counts. Nil when the app has no window on screen.
    static func displayIndex(ofApp processID: pid_t, windows: [[String: Any]], displayBounds: [CGRect]) -> Int? {
        let appWindowBounds = windows
            .filter { $0[kCGWindowOwnerPID as String] as? pid_t == processID }
            .compactMap { $0[kCGWindowBounds as String] as? [String: Any] }
            .compactMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        guard let largest = appWindowBounds.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
            return nil
        }
        return displayBounds.firstIndex { $0.contains(CGPoint(x: largest.midX, y: largest.midY)) }
    }

    // The presentation options are system-wide, so the front app's window tells which display it covers.
    private static func isShowingFrontmostApp(on screen: NSScreen) -> Bool {
        let screens = NSScreen.screens
        guard let processID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let windows = CGWindowListCopyWindowInfo(
                  [.optionOnScreenOnly, .excludeDesktopElements],
                  kCGNullWindowID
              ) as? [[String: Any]],
              let index = displayIndex(
                  ofApp: processID,
                  windows: windows,
                  displayBounds: screens.map { $0.displayID.map(CGDisplayBounds) ?? .null }
              ) else {
            // A game can hide the menu bar before its window appears.
            return screen == NSScreen.main
        }
        return screens[index] == screen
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
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    var displayUUID: String? {
        guard let displayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
