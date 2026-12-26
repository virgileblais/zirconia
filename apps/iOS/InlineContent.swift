import QuickLook
import SwiftUI
import WebKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

struct FilePreview: UIViewControllerRepresentable {
    let url: URL
    final class Source: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.url = url
            controller.reloadData()
        }
    }
}

final class InlineHost: UIView {
    private(set) var block: Block
    private var pointSize: CGFloat
    private let text: String
    private let content: UIView
    private let hosting: UIHostingController<InlineCard>?
    private static func noteText(_ block: Block, buffer: NoteBuffer) -> String {
        block.kind == "table" ? buffer.source.slice(block.range) : ""
    }
    init(_ block: Block, buffer: NoteBuffer, tab: NoteTab, space: Workspace, size: CGFloat) {
        self.block = block
        pointSize = size
        text = Self.noteText(block, buffer: buffer)
        let card = InlineCard(block: block, text: text, tab: tab, space: space, size: size)
        // AVKit and Quick Look present child view controllers. A cell's
        // UIHostingConfiguration cannot contain a UIViewControllerRepresentable.
        if block.kind == "embed" {
            let host = UIHostingController(rootView: card)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            hosting = host
            content = host.view
        } else {
            hosting = nil
            content = UIHostingConfiguration { card }.margins(.all, 0).makeContentView()
        }
        super.init(frame: .zero)
        addSubview(content)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { nil }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let hosting else { return }
        if window == nil {
            hosting.willMove(toParent: nil)
            hosting.removeFromParent()
            return
        }
        var responder: UIResponder? = superview
        while let r = responder {
            if let parent = r as? UIViewController {
                if hosting.parent !== parent {
                    parent.addChild(hosting)
                    hosting.didMove(toParent: parent)
                }
                break
            }
            responder = r.next
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
    func matches(_ block: Block, buffer: NoteBuffer, size: CGFloat) -> Bool {
        pointSize == size && self.block.range == block.range && self.block.kind == block.kind
            && self.block.width == block.width && self.block.height == block.height && self.block.label == block.label
            && self.block.target == block.target && self.block.icon == block.icon && self.block.color == block.color
            && text == Self.noteText(block, buffer: buffer)
    }

    // Keep the child controller and SwiftUI state (player, page or zoom)
    // alive while the source and display offsets move during typing.
    func rebase(_ next: Block, tab: NoteTab, space: Workspace, size: CGFloat) {
        guard let hosting else { return }
        block = next
        pointSize = size
        hosting.rootView = InlineCard(block: next, text: text, tab: tab, space: space, size: size)
    }
    static func dimensions(_ block: Block, buffer: NoteBuffer, width: CGFloat, fontSize: CGFloat, aspect: CGFloat?)
        -> CGSize
    {
        var w = width
        var h: CGFloat = 140
        switch block.kind {
        case "table":
            let lines = buffer.source.slice(block.range).split(separator: "\n").filter { !$0.hasPrefix("<!--") }.count
            h = CGFloat(min(9, max(1, lines - 1))) * 40 + 2
        case "callout":
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: fontSize * 0.94)]
            let rect = block.target.ns.boundingRect(
                with: CGSize(width: max(60, width - 57), height: 10000),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
            h = ceil(rect.height) + fontSize * 1.3 + 37
        case "mermaid": h = min(360, width * 0.65)
        default:
            if block.width > 0 { w = min(w, CGFloat(block.width)) }
            let media = MediaTarget(block.target)
            switch FileKind(media.file) {
            case .image, .video: h = min(1600, w / (aspect ?? (media.file.ext == "svg" ? 3.4 : 1.6)))
            case .audio: h = 82
            case .model: h = w * 0.62
            case .pdf, .document: h = min(480, w * 1.13)
            default: h = media.isRemote ? 288 : 202
            }
            if block.height > 0 { h = CGFloat(block.height) * min(1, w / CGFloat(max(1, block.width))) }
        }
        return CGSize(width: w, height: min(4096, max(44, h)))
    }
}

private struct InlineCard: View {
    let block: Block
    let text: String
    let tab: NoteTab
    let space: Workspace
    let size: CGFloat
    @State private var resizing = false
    var body: some View {
        Group {
            switch block.kind {
            case "callout":
                Button {
                    space.editingBlock = block
                    space.panel = .callout
                } label: {
                    callout
                }.buttonStyle(.plain)
            case "mermaid":
                Button {
                    space.editingBlock = block
                    space.panel = .diagram
                } label: {
                    Diagram(source: block.target)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit diagram")
                .accessibilityIdentifier("diagram.open")
            case "table":
                InlineTable(text: text, tab: tab, space: space, block: block)
            default:
                EmbeddedFile(tab: tab, space: space, block: block)
                    .allowsHitTesting(!resizing)
                    .overlay {
                        if resizing { EmbedResize(tab: tab, space: space, block: block, editing: $resizing) }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit Markdown", systemImage: "pencil") { edit() }
            if block.kind == "embed" {
                Button("Open", systemImage: "arrow.up.right.square") { space.follow(block.target) }
                Button("Resize", systemImage: "arrow.up.left.and.arrow.down.right") { resizing = true }
                Button("Embed Settings", systemImage: "slider.horizontal.3") {
                    space.editingBlock = block
                    space.panel = .embed
                }.accessibilityIdentifier("embed.settings")
            }
        }
    }
    private func edit() {
        tab.select(NSRange(location: block.start, length: 0), edit: true)
    }
    private var callout: some View {
        let color = Color(uiColor: .named(block.color))
        return HStack(alignment: .top, spacing: 10) {
            Group {
                if UIImage(systemName: block.icon) != nil {
                    Image(systemName: block.icon)
                } else {
                    Text(String(block.icon.prefix(1)))
                }
            }.foregroundStyle(color)
            VStack(alignment: .leading, spacing: 5) {
                Text(block.label).fontWeight(.semibold).foregroundStyle(color)
                if !block.target.isEmpty {
                    Text((try? AttributedString(markdown: block.target)) ?? AttributedString(block.target))
                        .foregroundStyle(Color(uiColor: .ink)).multilineTextAlignment(.leading)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: size * 0.94)).padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct InlineTable: View {
    let text: String
    let tab: NoteTab
    let space: Workspace
    let block: Block
    @State private var sheet: Sheet?
    @State private var error: String?

    var body: some View {
        ZStack {
            if let sheet {
                let selected = destination(sheet)
                TableSurface(
                    sheet: sheet, sizing: tab.sizing(for: sheet, at: block.start),
                    selection: selected, reveal: selected == nil ? 0 : 1,
                    onResize: { sizing in
                        guard tab.buffer?.source.slice(block.range) == sheet.source else { return }
                        tab.tableSizes[block.start] = (sheet.source, sizing)
                    }
                ) { row, col in
                    guard let buffer = tab.buffer, buffer.source.slice(block.range) == sheet.source else { return }
                    tab.focus?(false)
                    space.panel = .table(
                        GridSession(
                            tab: tab, buffer: buffer, block: block, sheet: sheet,
                            cell: (row < 0 ? nil : row, col < 0 ? nil : col)))
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(.quaternary) }
            } else if let error {
                Button {
                    tab.select(NSRange(location: block.start, length: 0), edit: true)
                } label: {
                    VStack(spacing: 6) {
                        Label("Edit Markdown", systemImage: "tablecells").font(.callout)
                        Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }.buttonStyle(.plain)
            } else {
                ProgressView()
            }
        }
        .task(id: text) {
            do {
                let next = try await DispatchQueue.documents.perform { try Sheet.read(text) }
                if !Task.isCancelled { sheet = next }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func destination(_ sheet: Sheet) -> GridSelection? {
        guard !tab.target.fragment.isEmpty, case .grid(let index, let row, let col) = NoteAnchor(tab.target.fragment),
            let buffer = tab.buffer,
            buffer.model.blocks.lazy.filter({ $0.kind == "table" }).dropFirst(index - 1).first?.start == block.start,
            row.map(sheet.rows.indices.contains) ?? true,
            col.map(sheet.headers.indices.contains) ?? true
        else { return nil }
        if let row, let col { return .cells(GridArea(row, col, to: row, col)) }
        if let row { return .row(row) }
        if let col { return .column(col) }
        return nil
    }
}

struct EmbeddedFile: View {
    let tab: NoteTab
    let space: Workspace
    let block: Block
    @State private var resolved: (path: String, url: URL)?
    @State private var loaded = false
    var body: some View {
        let target = MediaTarget(block.target)
        ZStack {
            if target.isRemote, let url = MediaTarget.externalURL(block.target) {
                Website(url: url).id(url)
            } else if let resolved {
                MediaPreview(
                    url: resolved.url, path: resolved.path, target: target, focus: tab.previewFocus, embedded: true,
                    caption: block.embedCaption,
                    aspect: { ratio in
                        tab.reportAspect(ratio, for: block)
                    }
                ) {
                    space.follow(block.target)
                }.id(resolved.url)
            } else if !loaded {
                ProgressView()
            } else {
                Button {
                    space.follow(block.target)
                } label: {
                    Label(block.target, systemImage: "questionmark.folder")
                        .font(.callout).lineLimit(3).padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .subtle))
                }.buttonStyle(.plain)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .task(id: [block.target, tab.path]) {
            defer { loaded = true }
            let from = tab.path
            guard block.kind == "embed", let vault = tab.book.vault, !target.isRemote else { return }
            let match: (path: String, url: URL)? = try? await vault.resolving.perform {
                guard let path = vault.resolve(block.target, from: from), vault.relative(vault.url(path)) == path else {
                    return nil
                }
                return (path, vault.url(path))
            }
            if !Task.isCancelled { resolved = match }
        }
    }
}

struct MediaPreview: View {
    let url: URL
    let path: String
    let target: MediaTarget
    let focus: PreviewFocus
    var embedded = false
    var caption: String?
    var aspect: ((CGFloat) -> Void)?
    var open: (() -> Void)?
    var body: some View {
        let kind = FileKind(url.path)
        switch kind {
        case .model:
            ModelPreview(url: url, focus: focus, embedded: embedded)
        case .video, .audio:
            Playback(url: url, path: path, target: target, video: kind == .video, aspect: aspect)
        case .pdf:
            PagePreview(url: url, path: path, target: target)
        case .image:
            PictureViewport(url: url, focus: focus, embedded: embedded, caption: caption, aspect: aspect, open: open)
        case .markdown, .text:
            if embedded { NoteExcerpt(url: url, target: target, open: open) } else { FilePreview(url: url) }
        default:
            FilePreview(url: url)
        }
    }
}

private struct NoteExcerpt: View {
    let url: URL
    let target: MediaTarget
    var open: (() -> Void)?
    @State private var text: AttributedString?
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button {
                open?()
            } label: {
                Label(url.deletingPathExtension().lastPathComponent, systemImage: "arrow.up.right").font(
                    .subheadline.weight(.medium))
            }
            if let text {
                ScrollView {
                    Text(text).font(.subheadline).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .subtle))
        .task(id: target) {
            text = try? await DispatchQueue.documents.perform {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var source = String(decoding: try file.read(upToCount: 65536) ?? Data(), as: UTF8.self)
                guard FileKind(url.path) == .markdown else { return AttributedString(source) }
                if !target.fragment.isEmpty, let model = try? Markdown.parse(source),
                    let range = NoteAnchor(target.fragment).locate(in: source, model: model)
                {
                    source = source.ns.substring(from: range.location)
                }
                return
                    (try? AttributedString(
                        markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                    ?? AttributedString(source)
            }
            if text == nil { text = "Open the file to read it." }
        }
    }
}

struct LocalPicture: View {
    let url: URL
    let maximum: Int
    let aspect: ((CGFloat) -> Void)?
    @State private var image: UIImage?
    @State private var failure = false
    @State private var vectorReady = false
    var body: some View {
        ZStack {
            if failure {
                Label(url.lastPathComponent, systemImage: "photo.badge.exclamationmark")
            } else if url.path.ext == "svg" {
                VectorPicture(
                    url: url, aspect: aspect,
                    complete: { success in
                        vectorReady = success
                        failure = !success
                    }
                ).allowsHitTesting(false).accessibilityLabel(url.lastPathComponent)
                if !vectorReady {
                    Color(uiColor: .subtle).overlay { ProgressView().controlSize(.small) }
                }
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(url.lastPathComponent)
            } else {
                ProgressView()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .task(id: url) {
            guard url.path.ext != "svg" else { return }
            image = try? await DispatchQueue.documents.perform {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maximum,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                    let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                {
                    return UIImage(cgImage: thumbnail)
                }
                return UIImage(contentsOfFile: url.path)
            }
            failure = image == nil
            if let image, image.size.height > 0, !Task.isCancelled { aspect?(image.size.width / image.size.height) }
        }
    }
}

// Load the SVG as an image in an isolated page. SVG markup never participates
// in the page's DOM, runs a script or requests an external resource.
struct VectorPicture: UIViewRepresentable {
    let url: URL
    var source: Data?
    var aspect: ((CGFloat) -> Void)?
    var complete: ((Bool) -> Void)?
    @MainActor final class Load: NSObject, WKNavigationDelegate {
        var complete: ((Bool) -> Void)?
        var navigation: WKNavigation?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if self.navigation === navigation { complete?(true) }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if self.navigation === navigation { complete?(false) }
        }
        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            if self.navigation === navigation { complete?(false) }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            complete?(false)
        }
        var url: URL?
        var source: Data?
        var task: Task<Void, Never>?
        deinit { task?.cancel() }
    }
    func makeCoordinator() -> Load { Load() }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.suppressesIncrementalRendering = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.complete = complete
        guard context.coordinator.url != url || context.coordinator.source != source else { return }
        context.coordinator.source = source
        context.coordinator.url = url
        context.coordinator.task?.cancel()
        let load = context.coordinator
        load.task = Task { [weak load, weak view] in
            let result = try? await DispatchQueue.documents.perform {
                let data = try source ?? Data(contentsOf: url, options: .mappedIfSafe)
                return (data.base64EncodedString(), VectorDimensions.aspect(data))
            }
            guard let load, let view, !Task.isCancelled else { return }
            guard let (payload, ratio) = result else {
                load.complete?(false)
                return
            }
            if let ratio { aspect?(ratio) }
            let html = """
                <meta name="viewport" content="width=device-width,initial-scale=1">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
                <style> * { margin:0 } img { display:block;width:100%;height:100%;object-fit:contain } </style>
                <img src="data:image/svg+xml;base64,\(payload)">
                """
            load.navigation = view.loadHTMLString(html, baseURL: nil)
        }
    }
}
