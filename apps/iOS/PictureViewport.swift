import SwiftUI
import ZirconiaShared

@MainActor protocol ZoomTarget: AnyObject {
    /// A scale factor of zero restores the fitted view.
    func magnify(_ factor: CGFloat)
}

@MainActor final class PreviewFocus {
    weak var selected: ZoomTarget?
}

struct PictureViewport: UIViewRepresentable {
    let url: URL
    let focus: PreviewFocus
    let embedded: Bool
    let caption: String?
    let aspect: ((CGFloat) -> Void)?
    let open: (() -> Void)?
    func makeUIView(context: Context) -> PictureScroll { PictureScroll(self) }
    func updateUIView(_ view: PictureScroll, context: Context) {
        view.accessibilityLabel = caption ?? url.deletingPathExtension().lastPathComponent
    }
}

final class PictureScroll: UIScrollView, UIScrollViewDelegate, ZoomTarget {
    private let picture: UIView
    private let setup: PictureViewport
    private var previous: CGSize = .zero
    init(_ setup: PictureViewport) {
        self.setup = setup
        picture = UIHostingConfiguration {
            LocalPicture(url: setup.url, maximum: setup.embedded ? 2400 : 5200, aspect: setup.aspect)
        }.margins(.all, 0).makeContentView()
        super.init(frame: .zero)
        picture.isUserInteractionEnabled = false
        addSubview(picture)
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        maximumZoomScale = 12
        delegate = self
        let twice = UITapGestureRecognizer(target: self, action: #selector(toggle))
        twice.numberOfTapsRequired = 2
        addGestureRecognizer(twice)
        let once = UITapGestureRecognizer(target: self, action: #selector(choose))
        once.require(toFail: twice)
        addGestureRecognizer(once)
        if !setup.embedded { setup.focus.selected = self }
        isAccessibilityElement = true
        accessibilityIdentifier = "picture"
        accessibilityTraits = [.image, .adjustable]
        if setup.embedded { accessibilityTraits.insert(.button) }
        report()
    }
    required init?(coder: NSCoder) { nil }
    override func accessibilityIncrement() { magnify(1.5) }
    override func accessibilityDecrement() { magnify(1 / 1.5) }
    override func accessibilityActivate() -> Bool {
        if let open = setup.open { open() } else { magnify(zoomScale > 1 ? 0 : 2) }
        return true
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, bounds.size != previous else { return }
        previous = bounds.size
        setZoomScale(1, animated: false)
        picture.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
    }
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === panGestureRecognizer && zoomScale <= 1 && setup.embedded { return false }
        return super.gestureRecognizerShouldBegin(recognizer)
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        setup.focus.selected = self
    }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { report() }
    private func report() { accessibilityValue = "\(Int((zoomScale * 100).rounded()))%" }
    func magnify(_ factor: CGFloat) {
        setZoomScale(max(1, min(maximumZoomScale, zoomScale * factor)), animated: true)
    }
    @objc private func choose() {
        setup.focus.selected = self
        if zoomScale <= 1 { setup.open?() }
    }
    @objc private func toggle(_ tap: UITapGestureRecognizer) {
        setup.focus.selected = self
        if zoomScale > 1 {
            magnify(0)
            return
        }
        let p = tap.location(in: picture)
        zoom(
            to: CGRect(
                x: p.x - bounds.width / 4, y: p.y - bounds.height / 4,
                width: bounds.width / 2, height: bounds.height / 2), animated: true)
    }
}

/// Stop when the root element has been read. The actual artwork stays in an
/// isolated image element and never becomes executable page markup.
final class VectorDimensions: NSObject, XMLParserDelegate {
    private var aspect: CGFloat?
    static func aspect(_ data: Data) -> CGFloat? {
        let inspector = VectorDimensions()
        let parser = XMLParser(data: data.prefix(32768))
        parser.shouldResolveExternalEntities = false
        parser.delegate = inspector
        _ = parser.parse()
        return inspector.aspect
    }
    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        defer { parser.abortParsing() }
        guard name == "svg" else { return }
        let box = (attributes["viewBox"] ?? "").split { $0.isWhitespace || $0 == "," }.compactMap { Double($0) }
        func units(_ s: String) -> Double? { Double(s.hasSuffix("px") ? String(s.dropLast(2)) : s) }
        if let w = units(attributes["width"] ?? ""), let h = units(attributes["height"] ?? ""), w > 0, h > 0 {
            aspect = w / h
        } else if box.count == 4 && box[2] > 0 && box[3] > 0 {
            aspect = box[2] / box[3]
        }
    }
}
