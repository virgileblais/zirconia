import AppKit
import simd

/// Orthographic CAD camera. Rust centers the model in a unit sphere. Both pan
/// and cursor coordinates use the shorter side of the drawable as two units.
struct ModelCamera {
    enum Face: String, CaseIterable {
        case front, right, back, left, top, bottom
        var normal: SIMD3<Float> {
            switch self {
            case .front: return [0, -1, 0]
            case .right: return [1, 0, 0]
            case .back: return [0, 1, 0]
            case .left: return [-1, 0, 0]
            case .top: return [0, 0, 1]
            case .bottom: return [0, 0, -1]
            }
        }
    }
    private var elevation = atan(1 / sqrt(Float(2)))
    private var azimuth = -Float.pi / 4
    private(set) var scale: Float = 0.88
    var pan = SIMD2<Float>.zero
    var rotation: simd_quatf {
        let tilt = simd_quatf(angle: elevation - .pi / 2, axis: [1, 0, 0])
        return tilt * simd_quatf(angle: azimuth, axis: [0, 0, 1])
    }
    mutating func zoom(by factor: Float, around anchor: SIMD2<Float>) {
        guard factor.isFinite && factor > 0 else { return }
        let next = min(100, max(0.025, scale * factor))
        pan = anchor + (pan - anchor) * (next / scale)
        scale = next
    }
    static func scrollFactor(_ delta: CGFloat, precise: Bool) -> Float {
        exp(Float(delta) * (precise ? 0.012 : 0.14))
    }
    mutating func orbit(dx: CGFloat, dy: CGFloat) {
        azimuth = (azimuth + Float(dx) * 0.01).truncatingRemainder(dividingBy: .pi * 2)
        elevation = min(.pi / 2, max(-.pi / 2, elevation - Float(dy) * 0.01))
    }
    mutating func fit() {
        scale = 0.88
        pan = .zero
    }
    mutating func align(_ face: Face) {
        align(direction: face.normal)
    }
    mutating func align(direction: SIMD3<Float>) {
        guard direction != .zero else { return }
        let horizontal = hypot(direction.x, direction.y)
        elevation = atan2(direction.z, horizontal)
        azimuth = horizontal == 0 ? 0 : atan2(-direction.x, -direction.y)
        fit()
    }
}

/// Each visible face has its own two-dimensional coordinate system. Invert
/// its projection for picking so clicks follow the camera at every angle.
struct CubeFace {
    let face: ModelCamera.Face
    let normal: SIMD3<Float>
    let right: SIMD3<Float>
    let up: SIMD3<Float>
    let transform: CGAffineTransform
    let side: CGFloat

    init?(_ face: ModelCamera.Face, rotation: simd_quatf, bounds: NSRect) {
        let n = rotation.act(face.normal)
        guard n.z > 0.001, min(bounds.width, bounds.height) > 0 else { return nil }
        self.face = face
        normal = n
        up = face.normal.z == 0 ? [0, 0, 1] : [0, face.normal.z, 0]
        right = simd_cross(up, face.normal)
        let u = rotation.act(right)
        let v = rotation.act(up)
        side = min(bounds.width, bounds.height) * 0.26
        transform = CGAffineTransform(
            a: CGFloat(u.x), b: -CGFloat(u.y), c: -CGFloat(v.x), d: CGFloat(v.y),
            tx: bounds.midX + side * CGFloat(n.x), ty: bounds.midY - side * CGFloat(n.y))
    }

    var rect: NSRect { NSRect(x: -side, y: -side, width: 2 * side, height: 2 * side) }
    static let edge: CGFloat = 0.63

    func direction(at point: NSPoint) -> SIMD3<Float>? {
        let local = point.applying(transform.inverted())
        guard abs(local.x) <= side + 0.01, abs(local.y) <= side + 0.01 else { return nil }
        func component(_ value: CGFloat) -> Float {
            abs(value) < side * Self.edge ? 0 : (value < 0 ? -1 : 1)
        }
        return face.normal + right * component(local.x) - up * component(local.y)
    }

    func region(_ direction: SIMD3<Float>) -> NSRect? {
        guard simd_dot(face.normal, direction) == 1 else { return nil }
        func extent(_ c: Float) -> (CGFloat, CGFloat) {
            let inner = side * Self.edge
            if c < 0 { return (-side, side - inner) }
            if c > 0 { return (inner, side - inner) }
            return (-inner, 2 * inner)
        }
        let x = extent(simd_dot(right, direction))
        let y = extent(-simd_dot(up, direction))
        return NSRect(x: x.0, y: y.0, width: x.1, height: y.1)
    }
}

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
