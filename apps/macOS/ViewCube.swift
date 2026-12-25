import AppKit
import ZirconiaCore
import simd

final class ViewCube: Panel {
    weak var canvas: ModelCanvas?
    private var previous: NSPoint?
    private var moved = false
    private var tracking: NSTrackingArea?
    private var hover: SIMD3<Float>? { didSet { needsDisplay = true } }
    private var faces: [CubeFace] {
        let rotation = canvas?.camera.rotation ?? ModelCamera().rotation
        return ModelCamera.Face.allCases.compactMap { CubeFace($0, rotation: rotation, bounds: bounds) }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Drag to orbit. Click a face, edge or corner to align."
        setAccessibilityLabel("ViewCube")
        setAccessibilityHelp(toolTip)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    private func direction(for event: NSEvent) -> SIMD3<Float>? {
        let point = convert(event.locationInWindow, from: nil)
        return faces.lazy.compactMap { $0.direction(at: point) }.first
    }
    override func mouseEntered(with event: NSEvent) { hover = direction(for: event) }
    override func mouseMoved(with event: NSEvent) { hover = direction(for: event) }
    override func mouseExited(with event: NSEvent) { hover = nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for plane in faces {
            let n = plane.normal
            let light = CGFloat(0.6 * n.z + 0.4 * n.y - 0.23 * n.x)
            let value = darkMode ? 0.26 + 0.17 * light : 0.8 + 0.19 * light
            var projection = plane.transform
            let path = NSBezierPath(cgPath: CGPath(rect: plane.rect, transform: &projection))
            NSColor(srgbRed: value - 0.035, green: value, blue: min(1, value + 0.04), alpha: 1).setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.52).setStroke()
            path.lineWidth = 0.9
            path.stroke()
            context.saveGState()
            context.concatenate(plane.transform)
            if let hover, let rect = plane.region(hover) {
                NSColor.controlAccentColor.withAlphaComponent(0.45).setFill()
                rect.fill()
            }
            if n.z > 0.29 {
                let font = NSFont.systemFont(ofSize: min(10, plane.side * 0.33), weight: .semibold)
                let text = NSAttributedString(
                    string: plane.face.rawValue.uppercased(), attributes: [.font: font, .foregroundColor: NSColor.ink])
                text.draw(at: NSPoint(x: -text.size().width / 2, y: -text.size().height / 2))
            }
            context.restoreGState()
        }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(canvas)
        moved = false
        previous = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        guard let old = previous else { return }
        let point = event.locationInWindow
        guard moved || hypot(point.x - old.x, point.y - old.y) >= 3 else { return }
        moved = true
        hover = nil
        canvas?.navigate(dx: point.x - old.x, dy: point.y - old.y, flags: [.shift], anchor: .zero)
        previous = point
    }
    override func mouseUp(with event: NSEvent) {
        previous = nil
        guard !moved, let direction = direction(for: event) else { return }
        canvas?.align(direction: direction)
        hover = direction
    }
    override func scrollWheel(with event: NSEvent) { canvas?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { canvas?.magnify(with: event) }
}
