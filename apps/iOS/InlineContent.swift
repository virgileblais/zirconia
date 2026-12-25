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
    let block: Block
    private let text: String
    private let content: UIView
    private static func noteText(_ block: Block, buffer: NoteBuffer) -> String {
        block.kind == "table" ? buffer.source.slice(block.range) : ""
    }
    init(_ block: Block, buffer: NoteBuffer, tab: NoteTab, space: Workspace, size: CGFloat) {
        self.block = block
        text = Self.noteText(block, buffer: buffer)
        let card = InlineCard(block: block, text: text, tab: tab, space: space, size: size)
        content = UIHostingConfiguration { card }.margins(.all, 0).makeContentView()
        super.init(frame: .zero)
        addSubview(content)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
    }
    func matches(_ block: Block, buffer: NoteBuffer) -> Bool {
        self.block.range == block.range && self.block.kind == block.kind && self.block.label == block.label
            && self.block.target == block.target && self.block.icon == block.icon && self.block.color == block.color
            && text == Self.noteText(block, buffer: buffer)
    }
    static func dimensions(_ block: Block, buffer: NoteBuffer, width: CGFloat, fontSize: CGFloat) -> CGSize {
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
            case .image: h = w * (media.file.ext == "svg" ? 0.30 : 0.68)
            case .audio: h = 82
            case .model, .video: h = w * 0.62
            default: h = media.isRemote ? 198 : 144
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
                InlineTable(text: text).onTapGesture { edit() }
            default:
                EmbeddedFile(tab: tab, space: space, block: block)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit Markdown", systemImage: "pencil") { edit() }
            if block.kind == "embed" {
                Button("Open", systemImage: "arrow.up.right.square") { space.follow(block.target) }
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

struct InlineTable: View {
    let text: String
    var body: some View {
        if let sheet = try? Sheet.read(text) {
            GeometryReader { geometry in
                let width = max(106, (geometry.size.width - 2) / CGFloat(max(1, sheet.headers.count)))
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 0) {
                            ForEach(sheet.headers.indices, id: \.self) { col in
                                cell(sheet.headers[col], width: width, align: sheet.alignment[col]).fontWeight(
                                    .semibold)
                            }
                        }.background(Color(uiColor: .subtle))
                        ForEach(sheet.values.indices, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(sheet.values[row].indices, id: \.self) { col in
                                    let value = sheet.values[row][col]
                                    let color = sheet.colors[row][col]
                                    cell(value, width: width, align: sheet.alignment[col])
                                        .background(
                                            color.isEmpty ? Color.clear : Color(uiColor: .named(color)).opacity(0.14))
                                }
                            }
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(.quaternary) }
        } else {
            Label("Edit Table", systemImage: "tablecells")
        }
    }
    func cell(_ value: String, width: CGFloat, align: String) -> some View {
        Text(value).font(.subheadline).monospacedDigit().lineLimit(1).padding(.horizontal, 10)
            .frame(
                width: width, height: 40,
                alignment: align.hasSuffix(":") ? (align.hasPrefix(":") ? .center : .trailing) : .leading
            )
            .overlay { Rectangle().stroke(.quaternary, lineWidth: 0.5) }
    }
}

struct EmbeddedFile: View {
    let tab: NoteTab
    let space: Workspace
    let block: Block
    @State private var resolved: URL?
    @State private var loaded = false
    var body: some View {
        Group {
            if let resolved, FileKind(resolved.path) == .model {
                ModelPreview(url: resolved, embedded: true).id(resolved).clipShape(RoundedRectangle(cornerRadius: 16))
            } else {
                Button {
                    if block.kind == "embed" {
                        space.follow(block.target)
                    } else {
                        tab.select(NSRange(location: block.start, length: 0), edit: true)
                    }
                } label: {
                    Group {
                        if let resolved, FileKind(resolved.path) == .image {
                            LocalPicture(url: resolved)
                        } else if !loaded {
                            ProgressView()
                        } else {
                            let kind = FileKind(block.target)
                            Label(block.target, systemImage: kind.symbol)
                                .font(.callout).lineLimit(3).padding()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color(uiColor: .subtle), in: RoundedRectangle(cornerRadius: 16))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: block.target) {
            defer { loaded = true }
            let from = tab.path
            guard block.kind == "embed", let vault = tab.book.vault, !MediaTarget(block.target).isRemote else { return }
            resolved = try? await vault.resolving.perform {
                guard let path = vault.resolve(block.target, from: from), vault.relative(vault.url(path)) == path else {
                    return nil
                }
                return vault.url(path)
            }
        }
    }
}

struct LocalPicture: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failure = false
    var body: some View {
        Group {
            if url.path.ext == "svg" {
                VectorPicture(url: url).allowsHitTesting(false).accessibilityLabel(url.lastPathComponent)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(url.lastPathComponent)
            } else if failure {
                Label(url.lastPathComponent, systemImage: "photo.badge.exclamationmark")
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
                    kCGImageSourceThumbnailMaxPixelSize: 2400,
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
        }
    }
}

// Load the SVG as an image in an isolated page. SVG markup never participates
// in the page's DOM, runs a script or requests an external resource.
struct VectorPicture: UIViewRepresentable {
    let url: URL
    var source: Data?
    final class Load {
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
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.url != url || context.coordinator.source != source else { return }
        context.coordinator.source = source
        context.coordinator.url = url
        context.coordinator.task?.cancel()
        context.coordinator.task = Task {
            let payload = try? await DispatchQueue.documents.perform {
                try (source ?? Data(contentsOf: url, options: .mappedIfSafe)).base64EncodedString()
            }
            guard let payload, !Task.isCancelled else { return }
            let html = """
                <meta name="viewport" content="width=device-width,initial-scale=1">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
                <style> * { margin:0 } img { display:block;width:100%;height:100%;object-fit:contain } </style>
                <img src="data:image/svg+xml;base64,\(payload)">
                """
            view.loadHTMLString(html, baseURL: nil)
        }
    }
}
