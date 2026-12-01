import AppKit
import SwiftUI

/// The corner handle that resizes the floating panel. It is an AppKit view so that pressing it
/// can never count as dragging the window by its background.
struct ResizeGrip: NSViewRepresentable {
    static let size: CGFloat = 16

    let zoom: Double
    /// The zoom the grip was pressed at, and how far the pointer has travelled since: right and down are positive.
    let onDrag: (_ pressZoom: Double, _ offset: CGSize) -> Void

    func makeNSView(context: Context) -> ResizeGripView {
        ResizeGripView()
    }

    func updateNSView(_ view: ResizeGripView, context: Context) {
        view.zoom = zoom
        view.onDrag = onDrag
    }
}

final class ResizeGripView: NSView {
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
        let location = NSEvent.mouseLocation
        onDrag(press.zoom, CGSize(width: location.x - press.location.x, height: press.location.y - location.y))
    }

    override func mouseUp(with event: NSEvent) {
        press = nil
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
        NSCursor.frameResize(position: .bottomRight, directions: .all).set()
    }

    // Two short diagonal strokes in the corner, as faint as the rest of the panel chrome at rest.
    override func draw(_ dirtyRect: NSRect) {
        let strokes = NSBezierPath()
        for reach in [5.0, 10.0] {
            strokes.move(to: CGPoint(x: bounds.maxX - 1 - reach, y: bounds.minY + 1))
            strokes.line(to: CGPoint(x: bounds.maxX - 1, y: bounds.minY + 1 + reach))
        }
        strokes.lineWidth = 1.2
        strokes.lineCapStyle = .round
        NSColor.white.withAlphaComponent(0.35).setStroke()
        strokes.stroke()
    }
}
