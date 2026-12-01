import CoreGraphics

/// Works out which session the cursor is over in the floating panel while it lets clicks through.
/// A window that ignores the mouse gets no hover of its own, so this stands in for the hover of the
/// island's sprites and of the session rows. Every frame is in the content's own coordinates.
enum FloatingPanelHover {
    struct Target: Equatable {
        let sessionId: String
        let frame: CGRect
    }

    struct Targets: Equatable {
        /// Back to front, the order the island draws them in.
        var sprites: [Target] = []
        var rows: [Target] = []
        /// The part of the session list that shows; a row scrolled out of it can't be hovered.
        var rowsViewport: CGRect = .null

        func sessionId(at point: CGPoint) -> String? {
            if let sprite = sprites.last(where: { $0.frame.contains(point) }) {
                return sprite.sessionId
            }
            guard rowsViewport.contains(point) else { return nil }
            return rows.first { $0.frame.contains(point) }?.sessionId
        }
    }

    /// Where the island puts a sprite: centred on its bottom edge and then moved by its offsets, the same
    /// as the island's own tap targets. `xOffset` is how far the sprite is from the island's centre right now,
    /// so whatever moves a sprite sideways only has to pass the moved value.
    static func spriteFrame(xOffset: CGFloat, yOffset: CGFloat, spriteSize: CGFloat, islandSize: CGSize) -> CGRect {
        CGRect(
            x: islandSize.width / 2 + xOffset - spriteSize / 2,
            y: islandSize.height + yOffset - spriteSize,
            width: spriteSize,
            height: spriteSize
        )
    }
}
