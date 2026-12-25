import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

final class CalloutWidget: InlineContent, NSTextViewDelegate {
    private let mark = NSImageView()
    private let emoji = label("", 18)
    private let title: NSTextField
    private let body = NSTextView()
    private let edit = ActionButton("pencil", tip: "Edit callout", size: 13, color: .secondaryLabelColor)
    private let reveal = ActionButton(
        "chevron.left.forwardslash.chevron.right", tip: "Edit Markdown source", size: 12, color: .mutedInk)
    private let block: Block
    init(block: Block, size: CGFloat) {
        self.block = block
        let color = NSColor.named(block.color)
        title = label(block.label, size * 0.91, .semibold, color)
        super.init(frame: .zero)
        radius = 12
        fill = color.withAlphaComponent(0.088)
        if let icon = symbol(block.icon, 17, weight: .medium) {
            mark.image = icon
            mark.contentTintColor = color
        } else {
            emoji.stringValue = String(block.icon.prefix(1))
        }
        body.isEditable = false
        body.isSelectable = true
        body.drawsBackground = false
        body.textContainerInset = .zero
        body.textContainer?.lineFragmentPadding = 0
        body.delegate = self
        let doc = (try? Markdown.parse(block.target)) ?? Markdown()
        let projection = Projection(source: block.target, model: doc, live: true, active: nil, folded: [])
        let styled = EditorStyle(size: size * 0.91, live: true).styled(
            projection: projection,
            model: doc, active: nil, markdown: true, ext: "md")
        for link in doc.links {
            styled.addAttribute(.link, value: link.target, range: projection.visibleRange(link.range))
        }
        body.linkTextAttributes = [.foregroundColor: NSColor.zircon]
        body.textStorage?.setAttributedString(styled)
        edit.run = { [weak self] in self?.configure() }
        reveal.run = { [weak self] in self?.onSource?() }
        add(mark, emoji, title, body, reveal, edit)
        hoverChanged()
    }
    required init?(coder: NSCoder) { fatalError() }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let target = link as? String { onOpen?(target) }
        return true
    }
    override func hoverChanged() {
        edit.isHidden = !hovered
        reveal.isHidden = !hovered
    }
    override func preferredSize(width: CGFloat) -> NSSize {
        let rect = body.attributedString().boundingRect(
            with: NSSize(width: max(20, width - 66), height: 10000),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        return NSSize(width: width, height: block.target.isEmpty ? 48 : ceil(rect.height) + 57)
    }
    override func layout() {
        super.layout()
        mark.place(14, 11, 23, 23)
        emoji.place(14, 11, 24, 24)
        title.place(45, 13, bounds.width - 126, 20)
        body.place(45, 37, bounds.width - 62, bounds.height - 46)
        edit.place(bounds.width - 62, 8, 25, 25)
        reveal.place(bounds.width - 33, 8, 25, 25)
    }
    private func configure() {
        guard
            let input = prompt(
                "Edit callout",
                message: "Use an SF Symbol or emoji and a color name or hex value. Edit the body in Markdown.",
                fields: [
                    PromptField("Title", block.label), PromptField("Icon", block.icon),
                    PromptField("Color", block.color),
                ])
        else { return }
        let body = block.target.replacingOccurrences(of: "\n", with: "\n> ")
        let quote = body.isEmpty ? "" : "\n> " + body
        onChange?("> [!note|\(input[1])|\(input[2])] \(input[0])" + quote)
    }
}

private final class DragHandle: ActionButton {
    var changed: ((CGSize, Bool) -> Void)?
    private var origin = NSPoint.zero
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) { origin = event.locationInWindow }
    override func mouseDragged(with event: NSEvent) { drag(event, done: false) }
    override func mouseUp(with event: NSEvent) { drag(event, done: true) }
    private func drag(_ event: NSEvent, done: Bool) {
        let p = event.locationInWindow
        changed?(CGSize(width: p.x - origin.x, height: origin.y - p.y), done)
    }
}

final class EmbedWidget: InlineContent {
    private let block: Block
    private let raw: String
    private let target: MediaTarget
    private var kind: FileKind
    private let vault: Vault
    private let sourcePath: String
    private var filename: String?
    private var resolving = false
    private var missing = false
    private var retry = false
    private let container = Panel()
    private var tools: NSView?
    private var grip: DragHandle?
    private var aspect: CGFloat = 16 / 9
    var maximumMediaHeight: CGFloat = 580
    private var temporary: NSSize?
    private var dragStart: NSSize?
    private var available: CGFloat = 760
    private(set) var preview: FilePreview?
    var onNotice: ((String) -> Void)?

    init(block: Block, raw: String, vault: Vault, from path: String) {
        self.block = block
        self.raw = raw
        target = MediaTarget(block.target)
        self.vault = vault
        self.sourcePath = path
        kind = target.isRemote ? .other : FileKind(target.file)
        super.init(frame: .zero)
        container.wantsLayer = true
        container.layer?.masksToBounds = true
        container.layer?.cornerRadius = 12
        container.layer?.cornerCurve = .continuous
        container.fill = kind == .audio ? nil : .subtle
        addSubview(container)
    }
    required init?(coder: NSCoder) { fatalError() }
    // Reserve a slot immediately. Resolve paths and start native decoders
    // only near the viewport, preserving playback when a user scrolls away.
    override func updateVisibility(nearby: NSRect, retained: NSRect) {
        if !retained.intersects(frame), kind == .image, let preview {
            preview.removeFromSuperview()
            self.preview = nil
        }
        guard nearby.intersects(frame), preview == nil, !resolving, !missing || retry else { return }
        retry = false
        if target.isRemote || filename != nil {
            loadPreview()
            return
        }
        resolving = true
        let file = block.target
        let path = sourcePath
        vault.resolving.async { [weak self, vault] in
            guard self != nil else { return }
            let resolved = vault.resolve(file, from: path)
            DispatchQueue.main.async {
                guard let self else { return }
                self.resolving = false
                self.filename = resolved
                guard self.superview != nil, let clip = self.enclosingScrollView else { return }
                let viewport = clip.documentVisibleRect
                guard self.frame.intersects(viewport.insetBy(dx: 0, dy: -viewport.height)) else { return }
                if let resolved { self.kind = FileKind(resolved) }
                self.loadPreview()
            }
        }
    }
    func retryMissing() {
        if missing && !target.isRemote { retry = true }
    }

    private func loadPreview() {
        let url = target.isRemote ? URL(string: block.target) : filename.map(vault.url)
        if let url {
            let recovered = missing
            if recovered {
                missing = false
                container.dismissSubviews()
            }
            let viewer = FilePreview(url: url, target: target, compact: true)
            viewer.onSize = { [weak self] size in
                guard let self, size.height > 0 else { return }
                let oldHeight = self.preferredSize(width: self.available).height
                self.aspect = size.width / size.height
                if self.preferredSize(width: self.available).height != oldHeight { self.onHeightChange?() }
            }
            viewer.onCopy = { [weak self] seconds in
                guard let self, let path = self.filename else { return }
                copyString("[[/\(path.wikiComponent)#t=\(Int(seconds))]]")
                self.onNotice?("Timestamp link copied")
            }
            viewer.pin(to: container)
            preview = viewer
            if recovered { onHeightChange?() }
        } else if !missing {
            missing = true
            container.fill = .subtle
            EmptyPreview("File not found", detail: block.target, icon: "questionmark.folder").pin(to: container)
            onHeightChange?()
        }
    }
    // An attachment-heavy note only needs these views while the pointer
    // is over a particular embed, or while its size is being dragged.
    override func hoverChanged() {
        guard hovered || dragStart != nil else {
            tools?.removeFromSuperview()
            grip?.removeFromSuperview()
            tools = nil
            grip = nil
            return
        }
        guard tools == nil else { return }
        let tools = kind == .audio ? audioActions() : attachmentActions()
        let grip = DragHandle("arrow.down.right", tip: "Drag to resize", size: 11, weight: .medium) { [weak self] in
            self?.configure()
        }
        if kind != .audio { grip.useBezel(size: .small) }
        grip.changed = { [weak self] delta, done in self?.resizeEmbed(by: delta, done: done) }
        self.tools = tools
        self.grip = grip
        add(tools, grip)
        needsLayout = true
    }

    // The compact audio player already has its own glass. Keep the link
    // and playback track accessible even at the minimum attachment width.
    private func audioActions() -> NSView {
        let more = ActionButton("ellipsis", tip: "Attachment actions")
        let menu = NSMenu()
        menu.entry("Open Separately", "arrow.up.right") { [weak self] in
            if let self { self.onOpen?(self.block.target) }
        }
        menu.entry("Size and Clip Settings…", "arrow.up.left.and.arrow.down.right") { [weak self] in
            self?.configure()
        }
        menu.entry("Edit Markdown Source", "chevron.left.forwardslash.chevron.right") { [weak self] in
            self?.onSource?()
        }
        more.menu = menu
        more.run = { [weak more] in if let more { menu.show(below: more) } }
        return more
    }

    private func attachmentActions() -> NSView {
        let tools = Glass(radius: 16, interactive: true)
        let open = ActionButton("arrow.up.right", tip: "Open separately", size: 13) { [weak self] in
            if let self { self.onOpen?(self.block.target) }
        }
        let resize = ActionButton("arrow.up.left.and.arrow.down.right", tip: "Size and clip settings", size: 12) {
            [weak self] in self?.configure()
        }
        let reveal = ActionButton("chevron.left.forwardslash.chevron.right", tip: "Edit Markdown source", size: 12) {
            [weak self] in self?.onSource?()
        }
        tools.content.add(open, resize, reveal)
        open.place(4, 3, 28, 26)
        resize.place(34, 3, 28, 26)
        reveal.place(64, 3, 28, 26)
        return tools
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        container.frame = bounds
        if kind == .audio {
            tools?.place(w - 72, bounds.midY - 32, 28, 28)
        } else {
            tools?.place(kind == .model ? 8 : w - 104, 8, 96, 32)
        }
        grip?.place(w - 36, bounds.height - 36, 28, 28)
    }
    override func preferredSize(width: CGFloat) -> NSSize {
        available = width
        if let temporary { return temporary }
        let desired = block.width == 0 ? width : CGFloat(block.width)
        let w = min(width, max(min(170, width), desired))
        var h = CGFloat(block.height)
        if h > 0 && desired > width { h *= width / desired }
        if block.height == 0 {
            switch kind {
            case .audio: h = 84
            case .image, .video: h = w / max(0.01, aspect)
            case .model: h = min(420, w * 0.65)
            default: h = 370
            }
        }
        if kind == .image || kind == .video { h = min(h, maximumMediaHeight) }
        if missing { h = 128 }
        return NSSize(width: floor(w), height: ceil(min(1600, max(kind == .audio ? 78 : 72, h))))
    }
    func resizeEmbed(by delta: NSSize, done: Bool) {
        let base = dragStart ?? bounds.size
        dragStart = base
        let size = NSSize(
            width: min(available, max(170, base.width + delta.width)),
            height: kind == .audio ? 84 : min(1600, max(84, base.height + delta.height)))
        if done {
            temporary = nil
            dragStart = nil
            hoverChanged()
            persist(width: Int(size.width), height: Int(size.height), destination: block.target)
        } else {
            temporary = size
            onHeightChange?()
        }
    }

    private func configure() {
        let timed = kind == .audio || kind == .video
        var fields = [
            PromptField("Width", block.width == 0 ? "" : String(block.width), hint: "Fit note"),
            PromptField("Height", block.height == 0 ? "" : String(block.height), hint: "Automatic"),
        ]
        if timed {
            fields.append(PromptField("Start", target.start.map { String($0) } ?? "", hint: "0:31"))
            fields.append(PromptField("End", target.stop.map { String($0) } ?? "", hint: "0:47"))
        }
        guard
            let input = prompt(
                "Embed settings",
                message: timed
                    ? "Enter seconds or minutes:seconds. Trimming only changes playback in this note."
                    : "Set the size in points or leave it blank for automatic sizing.", fields: fields)
        else { return }
        var destination = block.target
        if timed {
            let start = MediaTarget.seconds(input[2])
            let stop = MediaTarget.seconds(input[3])
            if (!input[2].isEmpty && start == nil) || (!input[3].isEmpty && (stop ?? 0) <= (start ?? 0)) {
                onNotice?("Enter a valid start and a later end time.")
                return
            }
            destination = target.file
            if start != nil || stop != nil {
                destination += "#t=\(start ?? 0)"
                if let stop { destination += ",\(stop)" }
            }
        }
        let width = min(9999, max(0, Int(input[0]) ?? 0))
        let height = min(1600, max(0, Int(input[1]) ?? 0))
        persist(width: width, height: height, destination: destination)
    }

    private func persist(width: Int, height: Int, destination: String) {
        let size = width > 0 || height > 0 ? "|\(width)" + (height > 0 ? "x\(height)" : "") : ""
        if raw.hasPrefix("![[") {
            onChange?("![[\(destination)\(size)]]")
        } else {
            let caption = block.label.replacingOccurrences(
                of: #"(^|\|)\d+(x\d+)?$"#, with: "", options: .regularExpression)
            let url = destination.replacingOccurrences(of: " ", with: "%20")
            onChange?("![\(caption)\(size)](\(url))")
        }
    }
}

final class InvalidTable: InlineContent {
    init(_ message: String) {
        super.init(frame: .zero)
        fill = .subtle
        radius = 9
        EmptyPreview("Table source", detail: message, icon: "tablecells", button: "Edit Markdown") { [weak self] in
            self?.onSource?()
        }.pin(to: self)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func preferredSize(width: CGFloat) -> NSSize { NSSize(width: width, height: 148) }
}
