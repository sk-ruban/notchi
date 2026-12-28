import SwiftUI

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
