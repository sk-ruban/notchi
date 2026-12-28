import SwiftUI

/// Where each session's dot sits, so its colors can point at it from outside a scrolling list, which would
/// clip them.
struct SessionDotAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGPoint>] { [:] }

    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A session's dot, which opens its colors.
struct SessionColorDot: View {
    let session: SessionData
    /// Off where something else already spins for the session.
    var spinsWhileProcessing = true
    let isPicking: Bool
    let onPick: () -> Void

    @State private var isHovered = false

    private static let size: CGFloat = 5
    private static let ringSize: CGFloat = 13
    /// Reaches from a row's edge to its title, because missing the dot would open the session instead.
    private static let target = CGSize(width: 21, height: 24)

    var body: some View {
        Button(action: onPick) {
            indicator
                .frame(width: Self.size, height: Self.size)
                .overlay {
                    Circle()
                        .stroke(color.opacity(isHovered || isPicking ? 0.8 : 0), lineWidth: 1)
                        .frame(width: Self.ringSize, height: Self.ringSize)
                }
                .frame(width: Self.target.width, height: Self.target.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Color"))
        .onHover { isHovered = $0 }
        .anchorPreference(key: SessionDotAnchorKey.self, value: .center) { [session.id: $0] }
        // Takes no more room than the dot itself.
        .padding(.horizontal, (Self.size - Self.target.width) / 2)
        .padding(.vertical, (Self.size - Self.target.height) / 2)
    }

    @ViewBuilder
    private var indicator: some View {
        if session.isProcessing, spinsWhileProcessing {
            ProcessingSpinner(color: color)
        } else {
            Circle()
                .fill(color)
        }
    }

    private var color: Color {
        SessionColorStore.shared.accentColor(for: session)
    }
}
