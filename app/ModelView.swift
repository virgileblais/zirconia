import AppKit
import MetalKit
import simd

private struct ModelUniforms {
    let rotation: simd_float4x4
    let viewport: SIMD4<Float>
}

final class ModelCanvas: MTKView, MTKViewDelegate {
    private var commands: MTLCommandQueue!
    private var pipeline: MTLRenderPipelineState!
    private var depth: MTLDepthStencilState!
    private var vertices: MTLBuffer?
    private var vertexCount = 0
    private var pitch: Float = 0.25, yaw: Float = -0.55, zoom: Float = 2.62
    private var wireframe = false
    var loaded: ((Result<Int, Error>) -> Void)?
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
        setAccessibilityLabel("3D model. Drag to rotate, scroll to zoom, double-click to reset.")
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
                self.loaded?(.success(count / 3))
                self.needsDisplay = true
            }
        }
    }
    required init(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { reset() } else { NSCursor.closedHand.push() }
    }
    override func mouseUp(with event: NSEvent) { if event.clickCount != 2 { NSCursor.pop() } }
    override func mouseDragged(with event: NSEvent) {
        yaw += Float(event.deltaX) * 0.012
        pitch += Float(event.deltaY) * 0.012
        needsDisplay = true
    }
    override func scrollWheel(with event: NSEvent) {
        if superview?.enclosingScrollView != nil && !event.modifierFlags.contains(.option) {
            super.scrollWheel(with: event)
        } else {
            zoom = min(14, max(0.3, zoom * exp(Float(event.scrollingDeltaY) * 0.012)))
            needsDisplay = true
        }
    }
    override func magnify(with event: NSEvent) {
        zoom = min(14, max(0.3, zoom * Float(1 + event.magnification)))
        needsDisplay = true
    }
    func reset() {
        pitch = 0.25
        yaw = -0.55
        zoom = 2.62
        needsDisplay = true
    }
    func toggleWire() {
        wireframe.toggle()
        needsDisplay = true
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    func draw(in view: MTKView) {
        clearColor = darkMode ? MTLClearColorMake(0.12, 0.12, 0.16, 1) : MTLClearColorMake(0.955, 0.96, 0.98, 1)
        guard let vertices, let pass = currentRenderPassDescriptor, let target = currentDrawable,
            let buffer = commands.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        let x = simd_quatf(angle: pitch, axis: [1, 0, 0])
        let y = simd_quatf(angle: yaw, axis: [0, 1, 0])
        let aspect = max(0.01, Float(drawableSize.width / max(1, drawableSize.height)))
        var uniforms = ModelUniforms(
            rotation: simd_float4x4(x * y), viewport: [min(1, 1 / aspect), min(1, aspect), zoom, 0])
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setTriangleFillMode(wireframe ? .lines : .fill)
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
    private let info = label("Reading geometry…", 11, .medium, .secondaryLabelColor)
    private let reset = ActionButton("arrow.counterclockwise", tip: "Reset view", size: 13)
    private let wire = ActionButton("cube.transparent", tip: "Toggle wireframe", size: 14)
    init(url: URL) throws {
        canvas = try ModelCanvas(url: url)
        super.init(frame: .zero)
        canvas.pin(to: self)
        add(info, reset, wire)
        canvas.loaded = { [weak self] result in
            switch result {
            case .success(let n): self?.info.stringValue = "\(n.formatted()) triangles"
            case .failure(let error): self?.info.stringValue = error.localizedDescription
            }
        }
        reset.run = { [weak self] in self?.canvas.reset() }
        wire.run = { [weak self] in self?.canvas.toggleWire() }
        toolTip = "Drag to rotate. Pinch or Option-scroll to zoom."
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        info.place(14, bounds.height - 29, bounds.width - 100, 18)
        wire.place(bounds.width - 70, bounds.height - 35, 28, 28)
        reset.place(bounds.width - 38, bounds.height - 35, 28, 28)
    }
}
