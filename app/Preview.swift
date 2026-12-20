import AppKit
import ImageIO
import PDFKit
import QuickLookUI
import WebKit

final class EmptyPreview: Panel {
    private let icon: NSImageView
    private let title: NSTextField
    private let detail: NSTextField
    private let button: ActionButton
    init(
        _ text: String, detail message: String, icon symbolName: String, button caption: String = "",
        action: (() -> Void)? = nil
    ) {
        icon = iconView(symbolName, .zircon, 31)
        title = label(text, 16, .semibold, .ink)
        detail = label(message, 13, .regular, .mutedInk)
        button = ActionButton(title: caption, tip: caption, size: 13, weight: .medium, color: .zircon, action: action)
        super.init(frame: .zero)
        title.alignment = .center
        detail.alignment = .center
        add(icon, title, detail, button)
        button.isHidden = caption.isEmpty
        button.resting = NSColor.zircon.withAlphaComponent(0.09)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width
        let mid = bounds.midY
        let compact = bounds.height < 175
        icon.isHidden = compact
        icon.place(w / 2 - 25, mid - 72, 50, 40)
        title.place(14, mid - 24, w - 28, 23)
        detail.place(14, mid + 3, w - 28, 19)
        button.place(w / 2 - 76, mid + 32, 152, 30)
    }
}

final class WebPreview: Panel, WKNavigationDelegate {
    private let url: URL
    private var browser: WKWebView?
    var awaitingConsent: Bool { browser == nil }
    init(url: URL) {
        self.url = url
        super.init(frame: .zero)
        fill = .subtle
        // Opening someone else's Markdown must never contact a remote site.
        EmptyPreview(
            url.host ?? "Web preview", detail: "This page connects to an external site.",
            icon: "globe", button: "Load Website"
        ) { [weak self] in self?.load() }.pin(to: self)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func load() {
        openSession().load(URLRequest(url: url))
    }
    func openSession() -> WKWebView {
        dismissSubviews()
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: bounds, configuration: settings)
        view.navigationDelegate = self
        view.pin(to: self)
        browser = view
        return view
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        decisionHandler(["https", "http", "about"].contains(scheme) ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        browser = nil
        dismissSubviews()
        EmptyPreview("Page unavailable", detail: error.localizedDescription, icon: "globe", button: "Retry") {
            [weak self] in self?.load()
        }.pin(to: self)
    }
}

final class FilePreview: Panel {
    let kind: FileKind
    let url: URL
    private let compact: Bool
    private(set) var content: NSView?
    var onSize: ((NSSize) -> Void)?
    var onCopy: ((Double) -> Void)?
    private var look: QLPreviewView?
    var awaitingWebConsent: Bool { (content as? WebPreview)?.awaitingConsent == true }

    init(url: URL, target: MediaTarget, compact: Bool) {
        self.url = url
        self.compact = compact
        kind = FileKind(url.path)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 360))
        if !url.isFileURL {
            show(WebPreview(url: url))
            return
        }
        switch kind {
        case .audio, .video:
            let player = PlaybackView(url: url, target: target, compact: compact)
            player.copyTime = { [weak self] in self?.onCopy?($0) }
            player.failed = { [weak self] in self?.quickLook() }
            show(player)
        case .pdf:
            let viewer = PDFView()
            viewer.displayMode = .singlePageContinuous
            viewer.autoScales = true
            viewer.backgroundColor = .subtle
            viewer.displaysPageBreaks = true
            show(viewer)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let document = PDFDocument(url: url)
                DispatchQueue.main.async {
                    guard let self, let viewer = self.content as? PDFView else { return }
                    guard let document else {
                        self.quickLook()
                        return
                    }
                    viewer.document = document
                    viewer.autoScales = true
                    if target.fragment.hasPrefix("page="), let n = Int(target.fragment.dropFirst(5)), n > 0,
                        n <= document.pageCount,
                        let page = document.page(at: n - 1)
                    {
                        viewer.go(to: page)
                    }
                }
            }
        case .model:
            do { show(try ModelView(url: url)) } catch { quickLook() }
        case .image:
            show(Panel(fill: .subtle))
            loadImage()
        case .markdown, .text:
            showText()
        default: quickLook()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // Quick Look needs the old window while deactivating the preview.
        if newWindow == nil, window != nil, let preview = look {
            preview.close()
            look = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func show(_ view: NSView) {
        content?.removeFromSuperview()
        content = view
        view.pin(to: self)
    }

    private func loadImage() {
        let file = url
        let embedded = compact
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image: NSImage? = autoreleasepool {
                if embedded, !["svg", "gif", "svgz"].contains(file.pathExtension.lowercased()),
                    let src = CGImageSourceCreateWithURL(file as CFURL, nil)
                {
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1800,
                    ]
                    if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) {
                        return NSImage(cgImage: cg, size: .zero)
                    }
                }
                return NSImage(contentsOf: file)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let image, image.size.width > 0 && image.size.height > 0 else {
                    self.quickLook()
                    return
                }
                let viewer = NSImageView()
                viewer.image = image
                viewer.imageAlignment = .alignCenter
                viewer.imageScaling = .scaleProportionallyUpOrDown
                viewer.animates = true
                viewer.setAccessibilityLabel(file.lastPathComponent)
                if embedded {
                    self.show(viewer)
                } else {
                    let scroll = NSScrollView()
                    scroll.hasVerticalScroller = true
                    scroll.hasHorizontalScroller = true
                    scroll.autohidesScrollers = true
                    scroll.drawsBackground = false
                    scroll.allowsMagnification = true
                    scroll.minMagnification = 1
                    scroll.maxMagnification = 16
                    scroll.contentInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
                    viewer.frame = self.bounds
                    viewer.autoresizingMask = [.width, .height]
                    scroll.documentView = viewer
                    self.show(scroll)
                }
                self.onSize?(image.size)
            }
        }
    }
    private func showText() {
        let field = NSTextView()
        field.isEditable = false
        field.textContainerInset = NSSize(width: 14, height: 11)
        field.drawsBackground = false
        field.autoresizingMask = [.width]
        field.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = field
        scroll.backgroundColor = .subtle
        show(scroll)
        let path = url
        let isNote = kind == .markdown
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let contents = try? OpenFile(url: path).decoded.content else {
                DispatchQueue.main.async { self?.quickLook() }
                return
            }
            let large = contents.utf8.count > 262_144
            let model = isNote && !large ? (try? Markdown.parse(contents)) ?? Markdown() : Markdown()
            DispatchQueue.main.async {
                guard self != nil else { return }
                if large {
                    field.textStorage?.setAttributedString(
                        NSAttributedString(string: contents, attributes: EditorStyle(size: 15, live: false).typing))
                    return
                }
                let projection = Projection(source: contents, model: model, live: false, active: nil, folded: [])
                field.textStorage?.setAttributedString(
                    EditorStyle(size: 15, live: false).styled(
                        projection: projection, model: model, active: nil, markdown: isNote, ext: path.pathExtension))
            }
        }
    }

    private func quickLook() {
        guard look == nil else { return }
        if let preview = QLPreviewView(frame: bounds, style: compact ? .compact : .normal) {
            preview.shouldCloseWithWindow = false
            preview.autostarts = false
            preview.previewItem = url as NSURL
            look = preview
            show(preview)
        } else {
            show(EmptyPreview(url.lastPathComponent, detail: "No preview available for this file.", icon: "doc"))
        }
    }
}
