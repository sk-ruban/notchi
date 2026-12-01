import AppKit
import SwiftUI

/// The corner handle that resizes the floating panel. It sits in the corner that is free to move, so the
/// corner follows the pointer. It is an AppKit view so that pressing it can never count as dragging
/// the window by its background.
struct ResizeGrip: NSViewRepresentable {
    static let size: CGFloat = 16

    let corner: FloatingPanelCorner
    let zoom: Double
    /// The zoom the grip was pressed at, and how far the pointer has pulled its corner outwards since.
    let onDrag: (_ pressZoom: Double, _ offset: CGSize) -> Void

    func makeNSView(context: Context) -> ResizeGripView {
        ResizeGripView()
    }

    func updateNSView(_ view: ResizeGripView, context: Context) {
        view.corner = corner
        view.zoom = zoom
        view.onDrag = onDrag
    }
}

final class ResizeGripView: NSView {
    var corner = FloatingPanelCorner.bottomRight {
        didSet {
            guard corner != oldValue else { return }
            needsDisplay = true
        }
    }
    var zoom = 1.0
    var onDrag: (Double, CGSize) -> Void = { _, _ in }
    private var press: (zoom: Double, location: CGPoint)?

    // The isolated-deinit back-deploy shim aborts on macOS 15; this deinit only releases stored properties.
    nonisolated deinit {}

    override var mouseDownCanMoveWindow: Bool { false }

    // The panel is rarely the key window, and the first press on the grip should already resize.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        press = (zoom, NSEvent.mouseLocation)
    }

    // Screen coordinates, because the view itself moves and scales under the pointer as the panel resizes.
    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        onDrag(press.zoom, Self.outwardOffset(from: press.location, to: NSEvent.mouseLocation, corner: corner))
    }

    override func mouseUp(with event: NSEvent) {
        press = nil
    }

    /// How far the pointer has pulled a corner away from the panel, between two points on screen (y upwards).
    static func outwardOffset(from start: CGPoint, to end: CGPoint, corner: FloatingPanelCorner) -> CGSize {
        CGSize(
            width: corner.isRight ? end.x - start.x : start.x - end.x,
            height: corner.isBottom ? start.y - end.y : end.y - start.y
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func cursorUpdate(with event: NSEvent) {
        let position: NSCursor.FrameResizePosition = switch corner {
        case .topLeft: .topLeft
        case .topRight: .topRight
        case .bottomLeft: .bottomLeft
        case .bottomRight: .bottomRight
        }
        NSCursor.frameResize(position: position, directions: .all).set()
    }

    // Two short diagonal strokes hugging the corner, as faint as the rest of the panel chrome at rest.
    // The darker stroke under them keeps them in sight over the island, where the top corners are.
    override func draw(_ dirtyRect: NSRect) {
        let cornerX = corner.isRight ? bounds.maxX - 1 : bounds.minX + 1
        let cornerY = corner.isBottom ? bounds.minY + 1 : bounds.maxY - 1
        let inwardsX: CGFloat = corner.isRight ? -1 : 1
        let inwardsY: CGFloat = corner.isBottom ? 1 : -1

        let strokes = NSBezierPath()
        for reach in [5.0, 10.0] {
            strokes.move(to: CGPoint(x: cornerX + inwardsX * reach, y: cornerY))
            strokes.line(to: CGPoint(x: cornerX, y: cornerY + inwardsY * reach))
        }
        strokes.lineCapStyle = .round
        strokes.lineWidth = 2.4
        NSColor.black.withAlphaComponent(0.25).setStroke()
        strokes.stroke()
        strokes.lineWidth = 1.2
        NSColor.white.withAlphaComponent(0.35).setStroke()
        strokes.stroke()
    }
}
