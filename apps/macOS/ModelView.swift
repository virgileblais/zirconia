import AppKit

final class ModelView: Panel {
    let canvas: ModelCanvas
    private let info = label("Reading geometry…", 12, .medium, .mutedInk)
    private let home = ActionButton("house", tip: "Home view", size: 14)
    private let fit = ActionButton("arrow.up.left.and.arrow.down.right", tip: "Fit (F6)", size: 13)
    private let cube = ViewCube()
    init(url: URL) throws {
        canvas = try ModelCanvas(url: url)
        super.init(frame: .zero)
        // Composite the controls above the CAMetalLayer in their own layers.
        wantsLayer = true
        cube.wantsLayer = true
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
        let side = min(116, max(52, min(bounds.width * 0.32, bounds.height - 48)))
        cube.isHidden = bounds.width < 100 || bounds.height < 94
        cube.place(bounds.width - side - 10, 37, side, side)
        home.place(bounds.width - max(70, side) - 10, 8, 28, 28)
        fit.place(bounds.width - 38, 8, 28, 28)
    }
}
