import MetalKit
import ZirconiaCore
import simd

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

private struct ModelUniforms {
    let rotation: simd_float4x4
    let viewport: SIMD4<Float>
    let offset: SIMD4<Float>
}

final class ModelCanvas: MTKView, MTKViewDelegate {
    private var commands: MTLCommandQueue!
    private var pipeline: MTLRenderPipelineState!
    private var depth: MTLDepthStencilState!
    private var vertices: MTLBuffer?
    private var vertexCount = 0
    private(set) var camera = ModelCamera() {
        didSet {
            invalidateFrame()
            onCameraChange?()
        }
    }
    #if os(macOS)
        private var drag: (position: NSPoint, start: NSPoint)?
    #endif
    var onCameraChange: (() -> Void)?
    var loaded: ((Result<Void, Error>) -> Void)?
    private(set) var frames = 0
    // An optional capture on the verification path reads the resolved GPU
    // surface. The regular viewer keeps its drawable framebuffer-only.
    var inspectFrame: ((MTLCommandBuffer, MTLTexture) -> Void)?

    init(url: URL) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
            let program = Bundle.main.url(forResource: "Model", withExtension: "metal")
        else {
            throw AppError("Metal is unavailable.")
        }
        super.init(frame: CGRect(x: 0, y: 0, width: 480, height: 320), device: gpu)
        if CommandLine.arguments.contains("--self-test") { framebufferOnly = false }
        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        sampleCount = gpu.supportsTextureSampleCount(4) ? 4 : 1
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
        commands = queue
        let library = try gpu.makeLibrary(source: String(contentsOf: program, encoding: .utf8), options: nil)
        let p = MTLRenderPipelineDescriptor()
        p.vertexFunction = library.makeFunction(name: "modelVertex")
        p.fragmentFunction = library.makeFunction(name: "modelColor")
        p.colorAttachments[0].pixelFormat = colorPixelFormat
        p.depthAttachmentPixelFormat = depthStencilPixelFormat
        p.rasterSampleCount = sampleCount
        pipeline = try gpu.makeRenderPipelineState(descriptor: p)
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .less
        d.isDepthWriteEnabled = true
        depth = gpu.makeDepthStencilState(descriptor: d)
        delegate = self
        #if os(macOS)
            setAccessibilityLabel("3D model")
            setAccessibilityHelp(
                "Middle drag to pan, Shift-middle drag to orbit. Scroll, pinch or use Command plus or minus to zoom. Press F6 to fit."
            )
        #else
            accessibilityLabel = "3D model"
            accessibilityHint = "Drag to rotate. Use two fingers to pan or pinch to zoom. Double tap to fit."
            isAccessibilityElement = true
            accessibilityTraits = [.image, .allowsDirectInteraction]
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ModelCanvas, _: UITraitCollection) in
                view.invalidateFrame()
            }
        #endif
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let count: Int
            let buffer: MTLBuffer?
            do {
                (count, buffer) = try withModelVertices(at: url) { vertices, count in
                    (
                        count,
                        gpu.makeBuffer(
                            bytes: vertices.baseAddress!, length: vertices.count, options: .storageModeShared)
                    )
                }
            } catch {
                DispatchQueue.main.async { self?.loaded?(.failure(error)) }
                return
            }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let buffer else {
                    self.loaded?(.failure(AppError("Unable to allocate model memory.")))
                    return
                }
                self.vertices = buffer
                self.vertexCount = count
                self.loaded?(.success(()))
                self.invalidateFrame()
            }
        }
    }
    required init(coder: NSCoder) { fatalError() }

    private var cameraScale: Float { 2 / max(1, Float(min(bounds.width, bounds.height))) }

    #if os(macOS)
        private func invalidateFrame() { needsDisplay = true }
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        override func otherMouseDown(with event: NSEvent) {
            guard event.buttonNumber == 2 else {
                super.otherMouseDown(with: event)
                return
            }
            window?.makeFirstResponder(self)
            if event.clickCount == 2 {
                fit()
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            drag = (point, point)
            NSCursor.closedHand.set()
        }
        override func otherMouseUp(with event: NSEvent) {
            guard event.buttonNumber == 2 else {
                super.otherMouseUp(with: event)
                return
            }
            drag = nil
            NSCursor.arrow.set()
        }
        override func otherMouseDragged(with event: NSEvent) {
            guard event.buttonNumber == 2, let old = drag else {
                super.otherMouseDragged(with: event)
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            navigate(
                dx: point.x - old.position.x, dy: point.y - old.position.y, flags: event.modifierFlags,
                anchor: old.start)
            drag = (point, old.start)
        }
        func navigate(dx: CGFloat, dy: CGFloat, flags: NSEvent.ModifierFlags, anchor: NSPoint) {
            if flags.contains(.shift) && !flags.intersection([.control, .command]).isEmpty {
                zoom(by: exp(Float(dy) * 0.012), at: anchor)
            } else if flags.contains(.shift) {
                camera.orbit(dx: dx, dy: dy)
            } else {
                camera.pan += SIMD2<Float>(Float(dx), Float(dy)) * cameraScale
            }
        }
        func zoom(by factor: Float, at point: NSPoint) {
            let anchor = SIMD2<Float>(Float(point.x - bounds.midX), Float(point.y - bounds.midY)) * cameraScale
            camera.zoom(by: factor, around: anchor)
        }
        override func scrollWheel(with event: NSEvent) {
            let delta = event.scrollingDeltaY
            guard delta != 0 else { return }
            window?.makeFirstResponder(self)
            let point = convert(event.locationInWindow, from: nil)
            zoom(by: ModelCamera.scrollFactor(delta, precise: event.hasPreciseScrollingDeltas), at: point)
        }
        override func magnify(with event: NSEvent) {
            window?.makeFirstResponder(self)
            zoom(by: Float(1 + event.magnification), at: convert(event.locationInWindow, from: nil))
        }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 97 { fit() } else { super.keyDown(with: event) }
        }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            invalidateFrame()
        }

    #else
        private var darkMode: Bool { traitCollection.userInterfaceStyle == .dark }
        private func invalidateFrame() { setNeedsDisplay() }
        func pan(_ delta: CGPoint) {
            camera.pan += SIMD2<Float>(Float(delta.x), -Float(delta.y)) * cameraScale
        }
        func orbit(_ delta: CGPoint) { camera.orbit(dx: delta.x, dy: -delta.y) }
        func zoom(by factor: Float, at point: CGPoint) {
            let anchor = SIMD2<Float>(Float(point.x - bounds.midX), Float(bounds.midY - point.y)) * cameraScale
            camera.zoom(by: factor, around: anchor)
        }
    #endif
    func fit() { camera.fit() }
    func home() { camera = ModelCamera() }
    func align(_ face: ModelCamera.Face) { camera.align(face) }
    func align(direction: SIMD3<Float>) { camera.align(direction: direction) }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { invalidateFrame() }
    func draw(in view: MTKView) {
        clearColor = darkMode ? MTLClearColorMake(0.1, 0.112, 0.126, 1) : MTLClearColorMake(0.957, 0.969, 0.977, 1)
        guard let vertices, let pass = currentRenderPassDescriptor, let target = currentDrawable,
            let buffer = commands.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        let aspect = max(0.01, Float(drawableSize.width / max(1, drawableSize.height)))
        var uniforms = ModelUniforms(
            rotation: simd_float4x4(camera.rotation), viewport: [min(1, 1 / aspect), min(1, aspect), camera.scale, 0],
            offset: [camera.pan.x, camera.pan.y, 0, 0])
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ModelUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
        encoder.endEncoding()
        inspectFrame?(buffer, target.texture)
        buffer.present(target)
        buffer.commit()
        frames += 1
    }
}
