import AppKit
import SwiftUI

/// The colors someone can give a session. Tinting a sprite only changes its hue, so these stay well apart:
/// an account badge's blue and teal, or its orange and pink, come out too alike to tell two sprites apart.
enum SessionColor: String, CaseIterable, Sendable {
    case orange, blue, green, purple, pink

    var color: Color {
        switch self {
        case .orange: TerminalColors.claudeOrange
        case .blue: TerminalColors.iMessageBlue
        case .green: TerminalColors.green
        case .purple: TerminalColors.acceptEdits
        case .pink: TerminalColors.hotPink
        }
    }

    var displayName: String {
        switch self {
        case .orange: String(localized: "Orange")
        case .blue: String(localized: "Blue")
        case .green: String(localized: "Green")
        case .purple: String(localized: "Purple")
        case .pink: String(localized: "Pink")
        }
    }

    var hueDegrees: Double {
        Double(NSColor(color).usingColorSpace(.sRGB)?.hueComponent ?? 0) * 360
    }

    /// Rotating only the hue keeps the sprite's shading, outline and eyes, which a color multiply would darken.
    func spriteHueRotation(from family: NotchiSpriteFamily) -> Angle {
        .degrees(hueDegrees - family.baseHueDegrees)
    }
}

extension NotchiSpriteFamily {
    /// The hue each family's sprite sheets are drawn in, measured from their saturated pixels.
    var baseHueDegrees: Double {
        switch self {
        case .claude: 19
        case .codex: 218
        case .devin: 33
        }
    }
}
