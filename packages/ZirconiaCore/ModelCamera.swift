import CoreGraphics
import Foundation
import simd

/// Orthographic CAD camera. Rust centers the model in a unit sphere. Both pan
/// and cursor coordinates use the shorter side of the drawable as two units.
package struct ModelCamera {
    package init() {}

    package enum Face: String, CaseIterable {
        case front, right, back, left, top, bottom
        package var normal: SIMD3<Float> {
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
    package private(set) var scale: Float = 0.88
    package var pan = SIMD2<Float>.zero
    package var rotation: simd_quatf {
        let tilt = simd_quatf(angle: elevation - .pi / 2, axis: [1, 0, 0])
        return tilt * simd_quatf(angle: azimuth, axis: [0, 0, 1])
    }
    package mutating func zoom(by factor: Float, around anchor: SIMD2<Float>) {
        guard factor.isFinite && factor > 0 else { return }
        let next = min(100, max(0.025, scale * factor))
        pan = anchor + (pan - anchor) * (next / scale)
        scale = next
    }
    package static func scrollFactor(_ delta: CGFloat, precise: Bool) -> Float {
        exp(Float(delta) * (precise ? 0.012 : 0.14))
    }
    package mutating func orbit(dx: CGFloat, dy: CGFloat) {
        azimuth = (azimuth + Float(dx) * 0.01).truncatingRemainder(dividingBy: .pi * 2)
        elevation = min(.pi / 2, max(-.pi / 2, elevation - Float(dy) * 0.01))
    }
    package mutating func fit() {
        scale = 0.88
        pan = .zero
    }
    package mutating func align(_ face: Face) {
        align(direction: face.normal)
    }
    package mutating func align(direction: SIMD3<Float>) {
        guard direction != .zero else { return }
        let horizontal = hypot(direction.x, direction.y)
        elevation = atan2(direction.z, horizontal)
        azimuth = horizontal == 0 ? 0 : atan2(-direction.x, -direction.y)
        fit()
    }
}

/// Each visible face has its own two-dimensional coordinate system. Invert
/// its projection for picking so clicks follow the camera at every angle.
package struct CubeFace {
    package let face: ModelCamera.Face
    package let normal: SIMD3<Float>
    package let right: SIMD3<Float>
    package let up: SIMD3<Float>
    package let transform: CGAffineTransform
    package let side: CGFloat

    package init?(_ face: ModelCamera.Face, rotation: simd_quatf, bounds: CGRect) {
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

    package var rect: CGRect { CGRect(x: -side, y: -side, width: 2 * side, height: 2 * side) }
    package static let edge: CGFloat = 0.63

    package func direction(at point: CGPoint) -> SIMD3<Float>? {
        let local = point.applying(transform.inverted())
        guard abs(local.x) <= side + 0.01, abs(local.y) <= side + 0.01 else { return nil }
        func component(_ value: CGFloat) -> Float {
            abs(value) < side * Self.edge ? 0 : (value < 0 ? -1 : 1)
        }
        return face.normal + right * component(local.x) - up * component(local.y)
    }

    package func region(_ direction: SIMD3<Float>) -> CGRect? {
        guard simd_dot(face.normal, direction) == 1 else { return nil }
        func extent(_ c: Float) -> (CGFloat, CGFloat) {
            let inner = side * Self.edge
            if c < 0 { return (-side, side - inner) }
            if c > 0 { return (inner, side - inner) }
            return (-inner, 2 * inner)
        }
        let x = extent(simd_dot(right, direction))
        let y = extent(-simd_dot(up, direction))
        return CGRect(x: x.0, y: y.0, width: x.1, height: y.1)
    }
}
