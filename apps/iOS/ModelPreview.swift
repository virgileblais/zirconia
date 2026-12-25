import MetalKit
import SwiftUI
import ZirconiaCore

struct ModelPreview: View {
    let url: URL
    let focus: PreviewFocus
    var embedded = false
    @State private var scene: ModelCanvas?
    @State private var ready = false
    @State private var message: String?

    var body: some View {
        ZStack {
            Color(uiColor: .subtle)
            if let scene { ModelSurface(scene: scene, embedded: embedded, focus: focus).id(ObjectIdentifier(scene)) }
            if let message {
                Label(message, systemImage: "cube.transparent").multilineTextAlignment(.center)
                    .font(.callout).padding()
            } else if !ready {
                ProgressView("Reading geometry…").font(.caption)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let scene, ready {
                HStack(spacing: 4) {
                    Button("Home", systemImage: "house") { scene.home() }
                        .padding(.horizontal, 7).accessibilityIdentifier("model.home")
                    Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") { scene.fit() }
                        .padding(.horizontal, 7).accessibilityIdentifier("model.fit")
                    Menu("View", systemImage: "cube") {
                        ForEach(ModelCamera.Face.allCases, id: \.rawValue) { face in
                            Button(face.rawValue.capitalized) { scene.align(face) }
                        }
                    }.padding(.horizontal, 7).accessibilityIdentifier("model.align")
                }
                .buttonStyle(.plain).labelStyle(.iconOnly).font(.callout.weight(.medium))
                .controlSize(.large).padding(.horizontal, 12).frame(minHeight: 44).glassEffect().padding(10)
            }
        }
        .buttonStyle(.plain)
        .task(id: url) {
            ready = false
            message = nil
            scene = nil
            do {
                let view = try ModelCanvas(url: url)
                view.loaded = { [weak view] result in
                    guard view === scene else { return }
                    switch result {
                    case .success: ready = true
                    case .failure(let error): message = error.localizedDescription
                    }
                }
                scene = view
            } catch { message = error.localizedDescription }
        }
        .onDisappear { scene?.loaded = nil }
    }
}

private struct ModelSurface: UIViewRepresentable {
    let scene: ModelCanvas
    let embedded: Bool
    let focus: PreviewFocus
    func makeUIView(context: Context) -> OrbitView { OrbitView(scene: scene, embedded: embedded, focus: focus) }
    func updateUIView(_ view: OrbitView, context: Context) {}
}

extension ModelCanvas: ZoomTarget {
    func magnify(_ factor: CGFloat) {
        if factor == 0 { fit() } else { zoom(by: Float(factor), at: CGPoint(x: bounds.midX, y: bounds.midY)) }
    }
}
private final class OrbitView: UIView, UIGestureRecognizerDelegate {
    let scene: ModelCanvas
    let embedded: Bool
    let cube = OrientationCube()
    private let orbit = UIPanGestureRecognizer()
    private let pan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()

    let focus: PreviewFocus
    init(scene: ModelCanvas, embedded: Bool, focus: PreviewFocus) {
        self.focus = focus
        if !embedded { focus.selected = scene }
        self.scene = scene
        self.embedded = embedded
        super.init(frame: .zero)
        addSubview(scene)
        addSubview(cube)
        scene.onCameraChange = { [weak cube] in cube?.setNeedsDisplay() }
        cube.scene = scene
        orbit.maximumNumberOfTouches = 1
        orbit.addTarget(self, action: #selector(dragModel))
        pan.minimumNumberOfTouches = 2
        pan.addTarget(self, action: #selector(dragModel))
        pinch.addTarget(self, action: #selector(zoom))
        for gesture: UIGestureRecognizer in [orbit, pan, pinch] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        let fit = UITapGestureRecognizer(target: self, action: #selector(reset))
        fit.numberOfTapsRequired = 2
        scene.addGestureRecognizer(fit)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        scene.frame = bounds
        let side = min(132, min(bounds.height - 12, max(80, bounds.width * 0.29)))
        cube.isHidden = side < 65 || bounds.width < 154
        cube.frame = CGRect(x: bounds.width - side - 6, y: 6, width: side, height: side)
    }
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === orbit, embedded, !cube.frame.contains(gesture.location(in: self)) else { return true }
        let velocity = orbit.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        (a === pinch && b === pan) || (a === pan && b === pinch)
    }
    @objc private func dragModel(_ gesture: UIPanGestureRecognizer) {
        focus.selected = scene
        let delta = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        if gesture === pan { scene.pan(delta) } else { scene.orbit(delta) }
    }
    @objc private func zoom(_ gesture: UIPinchGestureRecognizer) {
        focus.selected = scene
        scene.zoom(by: Float(gesture.scale), at: gesture.location(in: scene))
        gesture.scale = 1
    }
    @objc private func reset() { scene.fit() }
}

private final class OrientationCube: UIView {
    weak var scene: ModelCanvas?
    private var faces: [CubeFace] {
        guard let scene else { return [] }
        return ModelCamera.Face.allCases.compactMap { CubeFace($0, rotation: scene.camera.rotation, bounds: bounds) }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        accessibilityLabel = "ViewCube"
        accessibilityHint = "Tap a face, edge or corner to align. Drag to orbit."
        accessibilityIdentifier = "model.cube"
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityCustomActions = ModelCamera.Face.allCases.map { face in
            UIAccessibilityCustomAction(name: face.rawValue.capitalized) { [weak self] _ in
                self?.scene?.align(face)
                return true
            }
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(pick)))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: OrientationCube, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pick(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if let direction = faces.lazy.compactMap({ $0.direction(at: point) }).first {
            scene?.align(direction: direction)
            UISelectionFeedbackGenerator(view: self).selectionChanged()
        }
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        for plane in faces {
            let n = plane.normal
            let light = CGFloat(0.6 * n.z + 0.4 * n.y - 0.23 * n.x)
            let value = traitCollection.userInterfaceStyle == .dark ? 0.26 + 0.17 * light : 0.8 + 0.19 * light
            var projection = plane.transform
            let path = UIBezierPath(cgPath: CGPath(rect: plane.rect, transform: &projection))
            UIColor(red: value - 0.035, green: value, blue: min(1, value + 0.04), alpha: 1).setFill()
            path.fill()
            UIColor.label.withAlphaComponent(0.52).setStroke()
            path.lineWidth = 0.9
            path.stroke()
            if n.z > 0.29 {
                context.saveGState()
                context.concatenate(plane.transform)
                let font = UIFont.systemFont(ofSize: min(10, plane.side * 0.33), weight: .semibold)
                let text = NSAttributedString(
                    string: plane.face.rawValue.uppercased(), attributes: [.font: font, .foregroundColor: UIColor.ink])
                text.draw(at: CGPoint(x: -text.size().width / 2, y: -text.size().height / 2))
                context.restoreGState()
            }
        }
    }
}
