import AppKit
import Observation
import SwiftUI

/// The color someone picks for a session, so its sprite and row stay recognizable when several run at once.
/// A pick follows the conversation like its random look (see `SessionLookKey`): it stays through a rename and
/// a restart, and a named conversation reopened under a new id gets it back. A session nobody picked a color
/// for keeps its random one, see `SessionAppearance`.
@MainActor
@Observable
final class SessionColorStore {
    static let shared = SessionColorStore()
    static let defaultsKey = "sessionColors"

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var colors: [String: ClaudeAccountColor]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        colors = stored.compactMapValues(ClaudeAccountColor.init(rawValue:))
    }

    func color(for session: SessionData) -> ClaudeAccountColor? {
        SessionLookKey.pickLookup(for: session).lazy.compactMap { self.colors[$0] }.first
    }

    /// Picking "Default" (nil) also clears an older pick the session would still find by folder.
    func setColor(_ color: ClaudeAccountColor?, for session: SessionData) {
        let keys = color == nil ? SessionLookKey.pickLookup(for: session) : SessionLookKey.picks(for: session)
        for key in keys {
            colors[key] = color
        }
        defaults.set(colors.mapValues(\.rawValue), forKey: Self.defaultsKey)
    }
}

extension NotchiSpriteFamily {
    /// The hue each family's sprite sheets are drawn in, measured from their saturated pixels. The cat's white
    /// and black coats have none: they are drawn in fixed colors and never tinted.
    var baseHueDegrees: Double? {
        switch self {
        case .claude: 19
        case .codex: 218
        case .devin: 33
        case .cat: 28
        case .catWhite, .catBlack: nil
        case .frog: 108
        case .ghost: 262
        case .octopus: 344
        }
    }
}

extension ClaudeAccountColor {
    var hueDegrees: Double {
        Double(NSColor(color).usingColorSpace(.sRGB)?.hueComponent ?? 0) * 360
    }

    /// Rotating only the hue keeps the sprite's shading, outline and eyes, which a color multiply would darken.
    /// Nil for a family drawn in fixed colors, which is never tinted.
    func spriteHueRotation(from family: NotchiSpriteFamily) -> Angle? {
        family.baseHueDegrees.map { .degrees(hueDegrees - $0) }
    }
}

/// Applies a session's sprite tint without adding a filter layer to untinted sprites.
struct SpriteHueRotation: ViewModifier {
    let angle: Angle?

    func body(content: Content) -> some View {
        if let angle {
            content.hueRotation(angle)
        } else {
            content
        }
    }
}

/// The "Color" submenu shown when right-clicking a session's row or sprite.
struct SessionColorMenu: View {
    let session: SessionData
    var store: SessionColorStore = .shared

    var body: some View {
        Menu(String(localized: "Color")) {
            Toggle(isOn: selection(nil)) {
                Text(String(localized: "Default"))
            }
            Divider()
            ForEach(ClaudeAccountColor.allCases, id: \.self) { color in
                Toggle(isOn: selection(color)) {
                    Label {
                        Text(color.displayName)
                    } icon: {
                        Image(nsImage: Self.swatch(for: color))
                    }
                }
            }
        }
    }

    private func selection(_ color: ClaudeAccountColor?) -> Binding<Bool> {
        Binding(
            get: { store.color(for: session) == color },
            set: { isOn in
                if isOn { store.setColor(color, for: session) }
            }
        )
    }

    // Menus render through NSMenu, which ignores SwiftUI tints, so the swatch is drawn as a non-template image.
    private static func swatch(for color: ClaudeAccountColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            NSColor(color.color).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
