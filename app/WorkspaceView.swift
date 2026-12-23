import AppKit

/// Native glass behind two independent buttons so content previews and text
/// editors share the same control (and the same keyboard shortcut).
final class ModePicker: Panel {
    let glass = Glass(radius: 18)
    private let lens = Crystal(fill: nil, radius: 15)
    let live = ActionButton(title: "Live", tip: "Live (⇧⌘E)", size: 12)
    let raw = ActionButton(title: "Raw", tip: "Raw (⇧⌘E)", size: 12)
    var onChange: ((Bool) -> Void)?
    var selectedSegment = 0 {
        didSet { if selectedSegment != oldValue { refresh() } }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        glass.style = .clear
        glass.addRim()
        glass.content.radius = 18
        glass.content.fill = NSColor.mutedInk.withAlphaComponent(0.10)
        glass.content.stroke = NSColor.labelColor.withAlphaComponent(0.06)
        glass.pin(to: self)
        glass.content.add(lens, live, raw)
        setAccessibilityLabel("Editor mode")
        for (index, button) in [live, raw].enumerated() {
            button.setAccessibilityRole(.radioButton)
            button.alignment = .center
            button.layer?.cornerRadius = 15
            button.run = { [weak self] in self?.onChange?(index == 0) }
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func refresh() {
        for (index, button) in [live, raw].enumerated() {
            let active = index == selectedSegment
            button.setAccessibilityValue(active ? 1 : 0)
            button.font = .systemFont(ofSize: 12, weight: active ? .semibold : .medium)
            button.contentTintColor = active ? .ink : .mutedInk
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = (bounds.width - 6) / 2
        live.place(3, 3, w, bounds.height - 6)
        raw.place(3 + w, 3, w, bounds.height - 6)
        lens.frame = selectedSegment == 0 ? live.frame : raw.frame
    }
}

final class FormattingBar: Panel {
    private let glass = Glass(radius: 20)
    private var buttons = [(NSView, CGFloat)]()
    private let style = ActionButton("chevron.down", title: "Text ", tip: "Paragraph style", size: 12, weight: .medium)
    let highlight = ActionButton("highlighter", tip: "Highlight yellow (⇧⌘H). Right-click for colors.", size: 14)
    private let more = ActionButton("ellipsis", tip: "More formatting and embeds", size: 15)
    private let dot = Panel(fill: .systemYellow, radius: 1.5)
    private let insert = ActionButton("paperclip", tip: "Insert attachment or website", size: 14)
    let widthButton = ActionButton("arrow.left.and.right", tip: "Use full page width", size: 14)
    var onLink: (() -> Void)?
    var onEmbed: (() -> Void)?
    var onWebsite: (() -> Void)?
    var onImport: (() -> Void)?
    weak var editor: SourceEditor?
    private let step: CGFloat = 32
    var idealWidth: CGFloat { buttons.reduce(18) { $0 + $1.1 } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(glass)
        glass.addRim()
        func item(_ b: NSView, _ width: CGFloat = 32) {
            buttons.append((b, width))
            glass.content.addSubview(b)
        }
        func icon(_ name: String, _ tip: String, _ run: @escaping (SourceEditor) -> Void) {
            item(
                ActionButton(name, tip: tip, size: 14, color: .ink) { [weak self] in
                    if let editor = self?.editor { run(editor) }
                })
        }
        func line() { item(Panel(fill: .separatorColor), 12) }
        style.imagePosition = .imageTrailing
        style.image = symbol("chevron.down", 9, weight: .medium)
        style.run = { [weak self] in if let self { self.styleMenu().show(below: self.style) } }
        item(style, 65)
        line()
        icon("bold", "Bold (⌘B)") { $0.wrap("**") }
        icon("italic", "Italic (⌘I)") { $0.wrap("*") }
        highlight.run = { [weak self] in self?.editor?.highlight() }
        highlight.menu = colors()
        item(highlight)
        glass.content.addSubview(dot)
        icon("strikethrough", "Strikethrough (⌘⇧X)") { $0.wrap("~~") }
        icon("chevron.left.forwardslash.chevron.right", "Inline code (⌘E)") { $0.wrap("`") }
        line()
        icon("link", "Insert link (⌘K)") { [weak self] _ in self?.onLink?() }
        icon("list.bullet", "Bullet list") { $0.prefix("- ") }
        icon("checklist", "Task list") { $0.prefix("- [ ] ") }
        icon("text.quote", "Insert callout") { $0.insertCallout() }
        icon("tablecells", "Insert table") { $0.insertTable() }
        insert.run = { [weak self] in self?.attachments() }
        item(insert)
        line()
        item(widthButton)
        more.run = { [weak self] in self?.moreMenu() }
        item(more)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let compact = bounds.width < 300
        let slot: CGFloat = compact ? 29 : step
        var w: CGFloat = 18
        var positions = [(NSView, CGFloat, CGFloat)]()
        for (view, preferred) in buttons {
            let width = preferred == step ? slot : preferred
            if (compact && (view === style || width == 12))
                || (view !== more && view !== widthButton && w + width + slot * (width == 12 ? 3 : 2) > bounds.width)
            {
                view.isHidden = true
                continue
            }
            view.isHidden = false
            positions.append((view, w - 9, width))
            w += width
        }
        glass.place((bounds.width - w) / 2, 2, w, 40)
        for (b, x, width) in positions {
            if width == 12 { b.place(x + 5, 11, 1, 18) } else { b.place(x, 5, width - 1, 30) }
        }
        dot.isHidden = highlight.isHidden
        dot.place(highlight.frame.midX - 7, 30, 14, 3)
    }

    func displayWidth(_ full: Bool) {
        let title = full ? "Use reading width" : "Use full page width"
        widthButton.toolTip = title
        widthButton.setAccessibilityLabel(title)
        widthButton.image = symbol(full ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.right", 14)
        widthButton.resting = full ? NSColor.zircon.withAlphaComponent(0.13) : nil
    }
    private func styleMenu() -> NSMenu {
        let menu = NSMenu()
        menu.entry("Paragraph", "text.alignleft") { [weak self] in self?.editor?.prefix("") }
        for i in 1...6 {
            menu.entry("Heading \(i)") { [weak self] in self?.editor?.prefix(String(repeating: "#", count: i) + " ") }
        }
        menu.separator()
        menu.entry("Block quote", "text.quote") { [weak self] in self?.editor?.prefix("> ") }
        menu.entry("Numbered list", "list.number") { [weak self] in self?.editor?.prefix("1. ") }
        return menu
    }
    private func colors() -> NSMenu {
        let menu = NSMenu()
        for color in NSColor.colors {
            let entry = menu.entry(color.capitalized) { [weak self] in
                self?.editor?.highlight(color)
            }
            entry.image = symbol("circle.fill", 13)?.withSymbolConfiguration(
                .init(paletteColors: [NSColor.named(color)]))
        }
        menu.separator()
        menu.entry("Remove Highlight", "eraser") { [weak self] in self?.editor?.highlight(nil) }
        return menu
    }
    private func attachments() {
        let menu = NSMenu()
        menu.entry("Embed File…", "paperclip") { [weak self] in self?.onEmbed?() }
        menu.entry("Import and Embed…", "square.and.arrow.down") { [weak self] in self?.onImport?() }
        menu.entry("Mermaid Diagram…", "flowchart") { [weak self] in self?.editor?.insertDiagram() }
        menu.entry("Embed Website…", "globe") { [weak self] in self?.onWebsite?() }
        menu.show(below: insert)
    }
    private func moreMenu() {
        let menu = NSMenu()
        if style.isHidden {
            menu.addItem(withTitle: "Paragraph Style", action: nil, keyEquivalent: "").submenu = styleMenu()
        }
        if buttons.contains(where: { $0.0.isHidden }) {
            menu.entry("Bold", "bold") { [weak self] in self?.editor?.wrap("**") }
            menu.entry("Italic", "italic") { [weak self] in self?.editor?.wrap("*") }
            menu.entry("Strikethrough", "strikethrough") { [weak self] in self?.editor?.wrap("~~") }
            menu.addItem(withTitle: "Highlight", action: nil, keyEquivalent: "").submenu = colors()
            menu.entry("Inline Code", "chevron.left.forwardslash.chevron.right") { [weak self] in
                self?.editor?.wrap("`")
            }
            menu.separator()
        }
        menu.entry("Superscript", "textformat.superscript") { [weak self] in self?.editor?.wrap("^") }
        menu.entry("Subscript", "textformat.subscript") { [weak self] in self?.editor?.wrap("~") }
        menu.entry("Code Block", "chevron.left.forwardslash.chevron.right") { [weak self] in
            self?.editor?.wrap("```\n", "\n```", placeholder: "code")
        }
        menu.entry("Divider", "minus") { [weak self] in self?.editor?.insertBlock("---") }
        menu.separator()
        menu.entry("Link…", "link") { [weak self] in self?.onLink?() }
        menu.entry("Bullet List", "list.bullet") { [weak self] in self?.editor?.prefix("- ") }
        menu.entry("Task List", "checklist") { [weak self] in self?.editor?.prefix("- [ ] ") }
        menu.entry("Callout…", "text.quote") { [weak self] in self?.editor?.insertCallout() }
        menu.entry("Table", "tablecells") { [weak self] in self?.editor?.insertTable() }
        menu.entry("Mermaid Diagram…", "flowchart") { [weak self] in self?.editor?.insertDiagram() }
        menu.entry("Embed File…", "paperclip") { [weak self] in self?.onEmbed?() }
        menu.entry("Embed Website…", "globe") { [weak self] in self?.onWebsite?() }
        menu.show(below: more)
    }
}

private final class SidebarGrip: NSView {
    private var start: CGFloat = 0
    var onResize: ((CGFloat) -> Void)?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) {
        let p = event.locationInWindow.x
        onResize?(p - start)
        start = p
    }
}

final class WorkspaceView: Panel {
    private(set) var welcome: WelcomeView?
    func showWelcome(folder: @escaping () -> Void, file: @escaping () -> Void) {
        dismissWelcome()
        let landing = WelcomeView(openFolder: folder, openFile: file)
        welcome = landing
        landing.pin(to: self)
        window?.makeFirstResponder(landing.open)
    }
    func dismissWelcome() {
        welcome?.removeFromSuperview()
        welcome = nil
    }
    let editor = SourceEditor()
    let sidebar = Navigator()
    let toolbar = FormattingBar()
    let find = FindBar()
    let page = Panel(fill: .page)
    private let sidebarGlass = Glass(radius: 23, tint: NSColor.white.withAlphaComponent(0.035))
    private let resizeBar = SidebarGrip()
    let back = ActionButton("chevron.left", tip: "Go back (⌘[)", size: 14, weight: .medium, color: .mutedInk)
    let forward = ActionButton("chevron.right", tip: "Go forward (⌘])", size: 14, weight: .medium, color: .mutedInk)
    let showSidebar = ActionButton("sidebar.left", tip: "Toggle sidebar (⌘⌥S)", size: 16, color: .mutedInk)
    let mode = ModePicker()
    let star = ActionButton("star", tip: "Add to Favorites", size: 15, color: .mutedInk)
    let menuButton = ActionButton("ellipsis.circle", tip: "File actions", size: 15, color: .mutedInk)
    private let status = label("", 11.5, .regular, .mutedInk)
    private let readShield = Panel()
    var positionText: String { status.stringValue }
    private let bottomLine = Panel(fill: NSColor.hairline.withAlphaComponent(0.7))
    private let toast = label("", 12.5, .medium, .ink)
    private let toastGlass = Glass(radius: 15)
    private var hideNotice: DispatchWorkItem?
    private var viewer: NSView?
    private var hasFile = false
    private var hasNote = false
    private var sourcePreview = false
    private var editable = false
    var sidebarWidth: CGFloat = 248 { didSet { needsLayout = true } }
    var sidebarVisible = true { didSet { needsLayout = true } }
    var formatVisible = true { didSet { needsLayout = true } }
    var showFind = false { didSet { needsLayout = true } }
    override var mouseDownCanMoveWindow: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = .page
        editor.pin(to: page)
        sidebarGlass.addRim()
        sidebar.pin(to: sidebarGlass.content)
        toolbar.editor = editor
        find.editor = editor
        find.onClose = { [weak self] in self?.closeFind() }
        toast.alignment = .center
        toast.pin(to: toastGlass.content)
        toastGlass.isHidden = true
        resizeBar.onResize = { [weak self] delta in
            if let self { self.sidebarWidth = min(440, max(200, self.sidebarWidth + delta)) }
        }
        add(
            page, toolbar, find, back, forward, mode, star, menuButton,
            bottomLine, status, sidebarGlass, resizeBar, showSidebar, toastGlass)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let left = sidebarVisible ? min(sidebarWidth, w * 0.37) : 0
        sidebarGlass.isHidden = !sidebarVisible
        resizeBar.isHidden = !sidebarVisible
        sidebarGlass.place(8, 6, left - 11, h - 14)
        resizeBar.place(left - 4, 18, 7, h - 36)
        showSidebar.place(left + 10, 15, 31, 30)
        back.place(left + 45, 15, 28, 30)
        forward.place(left + 74, 15, 28, 30)
        menuButton.place(w - 45, 15, 31, 30)
        star.place(w - 78, 15, 30, 30)
        mode.place(w - 196, 12, 110, 36)
        mode.isHidden = !hasNote && !sourcePreview
        let area = w - left
        toolbar.isHidden = !hasNote || !formatVisible
        if !toolbar.isHidden {
            let start = left + 106
            let end = mode.frame.minX - 5
            let width = min(toolbar.idealWidth, end - start)
            let x = min(end - width, max(start, left + (area - width) / 2))
            toolbar.place(x, 8, width, 44)
        }
        var y: CGFloat = 59
        find.isHidden = !showFind || !editable
        if !find.isHidden {
            let margin: CGFloat = area < 620 ? 12 : 24
            find.place(left + margin, y + 4, area - 2 * margin, find.height)
            y += find.height + 9
        }
        page.place(left, y, area, h - y - 38)
        bottomLine.place(left + 19, h - 38, w - left - 39, 1)
        status.place(left + 29, h - 28, w - left - 55, 17)
        let tw = min(area - 30, ceil(toast.intrinsicContentSize.width) + 38)
        toastGlass.place(left + (area - tw) / 2, h - 94, tw, 36)
    }

    // Hold the last frame, including its toolbar and position, until the
    // destination has been read and parsed. No temporary blank document.
    func prepareForRead() {
        find.cancelPending()
        if readShield.superview == nil { readShield.pin(to: page) }
        editor.text.isEditable = false
    }

    func show(path: String, view: NSView? = nil, fileKind: FileKind, favorite: Bool) {
        find.cancelPending()
        readShield.removeFromSuperview()
        editor.text.isEditable = true
        viewer?.removeFromSuperview()
        viewer = view
        editable = view == nil
        editor.isHidden = !editable
        hasFile = !path.isEmpty
        star.isEnabled = hasFile
        hasNote = editable && fileKind == .markdown
        sourcePreview = path.supportsSourcePreview
        if sourcePreview { mode.selectedSegment = editable ? 1 : 0 }
        if let view { view.pin(to: page) }
        showFind = false
        let file = Entry(path: path)
        setStar(favorite)
        if !editable { status.stringValue = file.name }
        needsLayout = true
    }

    func setStar(_ value: Bool) {
        star.image = symbol(value ? "star.fill" : "star", 15)
        star.contentTintColor = value ? .systemOrange : .mutedInk
        star.toolTip = value ? "Remove from Favorites" : "Add to Favorites"
    }
    func updatePosition() {
        guard editable else { return }
        let r = editor.sourceSelection
        let (line, col) = editor.positions.position(r.location)
        var info = ["Ln \(line.formatted()), Col \(col.formatted())"]
        if hasNote && !editor.large { info.append("\(editor.model.words.formatted()) words") }
        if r.length > 0 { info.append("\(r.length.formatted()) selected") }
        info.append(editor.large ? "Large file · Raw" : hasNote ? "Markdown" : editor.path.ext.uppercased())
        status.stringValue = info.joined(separator: "    ·    ")
        mode.selectedSegment = editor.live ? 0 : 1
    }
    func notice(_ message: String) {
        hideNotice?.cancel()
        toast.stringValue = message
        toastGlass.isHidden = false
        needsLayout = true
        let work = DispatchWorkItem { [weak self] in self?.toastGlass.isHidden = true }
        hideNotice = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }
    func openFind(replace: Bool = false) {
        guard editable else { return }
        showFind = true
        layoutSubtreeIfNeeded()
        find.start(replace: replace)
        layoutSubtreeIfNeeded()
    }
    func closeFind() {
        find.cancelPending()
        showFind = false
        window?.makeFirstResponder(editor.text)
    }
}
