import AppKit
import MetalKit
import simd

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
            needsDisplay = true
            onCameraChange?()
        }
    }
    private var drag: (position: NSPoint, start: NSPoint)?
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
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: 320), device: gpu)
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
        setAccessibilityLabel("3D model")
        setAccessibilityHelp(
            "Drag the middle button to pan or hold Shift to orbit. Use the wheel to zoom. Press F6 to fit.")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var error: UnsafeMutablePointer<CChar>?
            let model = z_model(url.path, &error)
            defer { z_model_free(model) }
            guard let pointer = model.vertices else {
                let issue = coreError(error)
                DispatchQueue.main.async { self?.loaded?(.failure(issue)) }
                return
            }
            let count = model.count
            let buffer = gpu.makeBuffer(
                bytes: pointer, length: count * 6 * MemoryLayout<Float>.stride, options: .storageModeShared)
            DispatchQueue.main.async {
                guard let self else { return }
                guard let buffer else {
                    self.loaded?(.failure(AppError("Unable to allocate model memory.")))
                    return
                }
                self.vertices = buffer
                self.vertexCount = count
                self.loaded?(.success(()))
                self.needsDisplay = true
            }
        }
    }
    required init(coder: NSCoder) { fatalError() }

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
            dx: point.x - old.position.x, dy: point.y - old.position.y, flags: event.modifierFlags, anchor: old.start)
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
    private var cameraScale: Float { 2 / max(1, Float(min(bounds.width, bounds.height))) }
    func zoom(by factor: Float, at point: NSPoint) {
        let anchor = SIMD2<Float>(Float(point.x - bounds.midX), Float(point.y - bounds.midY)) * cameraScale
        camera.zoom(by: factor, around: anchor)
    }
    override func scrollWheel(with event: NSEvent) {
        let flags = event.modifierFlags
        if enclosingScrollView != nil && window?.firstResponder !== self
            && flags.intersection([.option, .shift]).isEmpty
        {
            super.scrollWheel(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if event.hasPreciseScrollingDeltas && !flags.contains(.option) {
            navigate(dx: event.scrollingDeltaX, dy: -event.scrollingDeltaY, flags: flags, anchor: point)
        } else {
            let lines = Float(event.scrollingDeltaY) * (event.isDirectionInvertedFromDevice ? -1 : 1)
            zoom(by: exp(-lines * (event.hasPreciseScrollingDeltas ? 0.012 : 0.14)), at: point)
        }
    }
    override func magnify(with event: NSEvent) {
        zoom(by: Float(1 + event.magnification), at: convert(event.locationInWindow, from: nil))
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 97 { fit() } else { super.keyDown(with: event) }
    }
    func fit() { camera.fit() }
    func home() { camera = ModelCamera() }
    func align(_ face: ModelCamera.Face) { camera.align(face) }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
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

final class ModelView: Panel {
    let canvas: ModelCanvas
    private let info = label("Reading geometry…", 12, .medium, .mutedInk)
    private let home = ActionButton("house", tip: "Home view", size: 14)
    private let fit = ActionButton("arrow.up.left.and.arrow.down.right", tip: "Fit (F6)", size: 13)
    private let cube = OrientationCube()
    init(url: URL) throws {
        canvas = try ModelCanvas(url: url)
        super.init(frame: .zero)
        canvas.pin(to: self)
        add(info, cube, home, fit)
        canvas.loaded = { [weak self] result in
            switch result {
            case .success: self?.info.isHidden = true
            case .failure(let error): self?.info.stringValue = error.localizedDescription
            }
        }
        home.useBezel(size: .small)
        fit.useBezel(size: .small)
        cube.canvas = canvas
        canvas.onCameraChange = { [weak self] in self?.cube.needsDisplay = true }
        home.run = { [weak self] in self?.canvas.home() }
        fit.run = { [weak self] in self?.canvas.fit() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        info.place(14, bounds.height - 32, bounds.width - 28, 20)
        cube.isHidden = bounds.width < 290 || bounds.height < 190
        cube.place(bounds.width - 116, 21, 104, 104)
        home.place(bounds.width - 116, 10, 30, 30)
        fit.place(bounds.width - 42, 10, 30, 30)
    }
}
