import AppKit
import Carbon.HIToolbox

/// A borderless, always-on-top panel that shows the expanded island anywhere on screen,
/// for people who want their sessions in sight without opening the notch.
final class FloatingPanel: NSPanel {
    static let frameAutosaveName = "NotchiFloatingPanel"

    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = .floating
        // Stationary keeps it fixed on screen while a Space slides past underneath, the same as the notch
        // panel; without it the window rode away with the old desktop and popped back on the new one.
        collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .fullScreenAuxiliary,
            .ignoresCycle
        ]

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        isExcludedFromWindowsMenu = true
        isMovableByWindowBackground = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func miniaturize(_ sender: Any?) {}

    override func performMiniaturize(_ sender: Any?) {}

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow {
            makeKey()
        }
        super.sendEvent(event)
    }

    // Number keys answer a pending question here too, the same as in the notch panel.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty,
           event.keyCode != UInt16(kVK_Escape),
           let character = event.charactersIgnoringModifiers?.first,
           let optionNumber = Int(String(character)),
           optionNumber > 0 {
            NotificationCenter.default.post(
                name: .notchiQuestionOptionShortcut,
                object: optionNumber
            )
            return
        }

        super.keyDown(with: event)
    }
}
