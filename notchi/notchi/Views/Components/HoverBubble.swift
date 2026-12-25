import SwiftUI

extension View {
    /// The panel's own tooltip look. macOS hides `.help` tooltips while another app is in front, which is
    /// most of the time for the notch.
    func hoverBubble() -> some View {
        background(RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.13, green: 0.13, blue: 0.13)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .allowsHitTesting(false)
    }
}
