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
    mutating func orbit(dx: CGFloat, dy: CGFloat) {
        azimuth = (azimuth + Float(dx) * 0.01).truncatingRemainder(dividingBy: .pi * 2)
        elevation = min(.pi / 2, max(-.pi / 2, elevation - Float(dy) * 0.01))
    }
    mutating func fit() {
        scale = 0.88
        pan = .zero
    }
    mutating func align(_ face: Face) {
        elevation = 0
        azimuth = 0
        switch face {
        case .front: break
        case .back: azimuth = .pi
        case .right: azimuth = -.pi / 2
        case .left: azimuth = .pi / 2
        case .top: elevation = .pi / 2
        case .bottom: elevation = -.pi / 2
        }
        fit()
    }
}

/// Project the same basis vectors as the Metal camera so the indicated faces
/// double as hit targets even when the object is panned outside the viewport.
final class OrientationCube: HoverPanel {
    weak var canvas: ModelCanvas?
    private var faces: [(NSBezierPath, ModelCamera.Face)] = []
    private var previous: NSPoint?
    private var moved = false
    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Drag to orbit. Click a face for a standard view."
        setAccessibilityLabel("Standard views")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        guard let rotation = canvas?.camera.rotation else { return }
        faces.removeAll(keepingCapacity: true)
        let center = NSPoint(x: bounds.midX, y: bounds.midY + 6)
        let scale: CGFloat = 24
        func project(_ vector: SIMD3<Float>) -> NSPoint {
            NSPoint(x: center.x + scale * CGFloat(vector.x), y: center.y - scale * CGFloat(vector.y))
        }
        for face in ModelCamera.Face.allCases {
            let normal = rotation.act(face.normal)
            guard normal.z > 0.001 else { continue }
            let up: SIMD3<Float> = face.normal.z == 0 ? [0, 0, 1] : [0, face.normal.z, 0]
            let u = rotation.act(simd_cross(up, face.normal))
            let v = rotation.act(up)
            let path = NSBezierPath()
            path.move(to: project(normal - u + v))
            path.line(to: project(normal + u + v))
            path.line(to: project(normal + u - v))
            path.line(to: project(normal - u - v))
            path.close()
            faces.append((path, face))
            let light = CGFloat(0.6 * normal.z + 0.4 * normal.y - 0.23 * normal.x)
            let value = darkMode ? 0.26 + 0.17 * light : 0.8 + 0.19 * light
            NSColor(srgbRed: value - 0.035, green: value, blue: min(1, value + 0.04), alpha: 0.97).setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(hovered ? 0.76 : 0.44).setStroke()
            path.lineWidth = 0.85
            path.stroke()
            guard normal.z > 0.32 else { continue }
            let origin = project(normal)
            let transform = NSAffineTransform()
            transform.transformStruct = NSAffineTransformStruct(
                m11: CGFloat(u.x), m12: -CGFloat(u.y), m21: -CGFloat(v.x), m22: CGFloat(v.y), tX: origin.x, tY: origin.y
            )
            let text = NSAttributedString(
                string: face.rawValue.uppercased(),
                attributes: [.font: NSFont.systemFont(ofSize: 8.5, weight: .semibold), .foregroundColor: NSColor.ink])
            NSGraphicsContext.saveGraphicsState()
            transform.concat()
            text.draw(at: NSPoint(x: -text.size().width / 2, y: -text.size().height / 2))
            NSGraphicsContext.restoreGraphicsState()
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
        moved = true
        canvas?.navigate(dx: point.x - old.x, dy: point.y - old.y, flags: [.shift], anchor: .zero)
        previous = point
    }
    override func mouseUp(with event: NSEvent) {
        previous = nil
        guard !moved else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let face = faces.first(where: { $0.0.contains(point) })?.1 { canvas?.align(face) }
    }
}
