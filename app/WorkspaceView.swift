import AppKit

final class FormattingBar: Panel {
    private let glass = Glass(radius: 20)
    private var buttons = [(NSView, CGFloat)]()
    private let style = ActionButton("chevron.down", title: "Text ", tip: "Paragraph style", size: 12, weight: .medium)
    let highlight = ActionButton("highlighter", tip: "Highlight yellow (⇧⌘H). Right-click for colors.", size: 14)
    private let more = ActionButton("ellipsis", tip: "More formatting and embeds", size: 15)
    private let dot = Panel(fill: .systemYellow, radius: 1.5)
    private let insert = ActionButton("paperclip", tip: "Insert attachment or website", size: 14)
    var onLink: (() -> Void)?
    var onEmbed: (() -> Void)?
    var onWebsite: (() -> Void)?
    var onImport: (() -> Void)?
    weak var editor: SourceEditor?
    private let step: CGFloat = 32
    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(glass)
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
        style.run = { [weak self] in self?.styleMenu() }
        item(style, 65)
        line()
        icon("bold", "Bold (⌘B)") { $0.wrap("**") }
        icon("italic", "Italic (⌘I)") { $0.wrap("*") }
        icon("strikethrough", "Strikethrough (⌘⇧X)") { $0.wrap("~~") }
        highlight.run = { [weak self] in self?.editor?.highlight() }
        highlight.menu = colors()
        item(highlight)
        glass.content.addSubview(dot)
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
        more.run = { [weak self] in self?.moreMenu() }
        item(more)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let maxWidth = bounds.width - 22
        var w: CGFloat = 18
        var positions = [(NSView, CGFloat, CGFloat)]()
        for (view, width) in buttons {
            if view !== more && w + width + step > maxWidth {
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

    private func styleMenu() {
        let menu = NSMenu()
        menu.entry("Paragraph", "text.alignleft") { [weak self] in self?.editor?.prefix("") }
        for i in 1...6 {
            menu.entry("Heading \(i)") { [weak self] in self?.editor?.prefix(String(repeating: "#", count: i) + " ") }
        }
        menu.separator()
        menu.entry("Block quote", "text.quote") { [weak self] in self?.editor?.prefix("> ") }
        menu.entry("Numbered list", "list.number") { [weak self] in self?.editor?.prefix("1. ") }
        menu.show(below: style)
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
        menu.entry("Embed from Vault…", "paperclip") { [weak self] in self?.onEmbed?() }
        menu.entry("Import and Embed…", "square.and.arrow.down") { [weak self] in self?.onImport?() }
        menu.entry("Embed Website…", "globe") { [weak self] in self?.onWebsite?() }
        menu.show(below: insert)
    }
    private func moreMenu() {
        let menu = NSMenu()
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
    let inspector = Inspector()
    let toolbar = FormattingBar()
    let find = FindBar()
    let page = Panel(fill: .page)
    private let sidebarGlass = Glass(radius: 23, tint: NSColor.zircon.withAlphaComponent(0.027))
    private let resizeBar = SidebarGrip()
    let back = ActionButton("chevron.left", tip: "Go back (⌘[)", size: 14, weight: .medium, color: .mutedInk)
    let forward = ActionButton("chevron.right", tip: "Go forward (⌘])", size: 14, weight: .medium, color: .mutedInk)
    let showSidebar = ActionButton("sidebar.left", tip: "Show sidebar", size: 16, color: .mutedInk)
    let mode = NSSegmentedControl(labels: ["Live", "Raw"], trackingMode: .selectOne, target: nil, action: nil)
    let star = ActionButton("star", tip: "Add to Favorites", size: 15, color: .mutedInk)
    let details = ActionButton("sidebar.right", tip: "Toggle inspector (⌘⌥I)", size: 16, color: .mutedInk)
    let menuButton = ActionButton("ellipsis.circle", tip: "File actions", size: 15, color: .mutedInk)
    private let title = label("", 13, .medium, .ink)
    private let section = label("", 13, .regular, .mutedInk)
    private let separator = iconView("chevron.right", .tertiaryLabelColor, 10)
    private let status = label("", 11.5, .regular, .mutedInk)
    private let saved = label("", 11.5, .regular, .mutedInk)
    private let savedMark = iconView("checkmark.circle", .secondaryLabelColor, 12)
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
    var inspectorVisible = true { didSet { needsLayout = true } }
    var formatVisible = true { didSet { needsLayout = true } }
    var showFind = false { didSet { needsLayout = true } }
    var isInspectorOpen: Bool { !inspector.isHidden }
    override var mouseDownCanMoveWindow: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = .page
        editor.pin(to: page)
        sidebar.pin(to: sidebarGlass.content)
        inspector.editor = editor
        toolbar.editor = editor
        find.editor = editor
        find.onClose = { [weak self] in self?.closeFind() }
        toast.alignment = .center
        toast.pin(to: toastGlass.content)
        toastGlass.isHidden = true
        mode.segmentStyle = .rounded
        mode.controlSize = .regular
        mode.selectedSegment = 0
        mode.setWidth(46, forSegment: 0)
        mode.setWidth(46, forSegment: 1)
        mode.toolTip = "Live formatting or Markdown source (⌘⇧E)"
        mode.setAccessibilityLabel("Editor mode")
        resizeBar.onResize = { [weak self] delta in
            if let self { self.sidebarWidth = min(440, max(200, self.sidebarWidth + delta)) }
        }
        add(
            page, inspector, toolbar, find, back, forward, title, section, separator, mode, star, details, menuButton,
            bottomLine, status, saved, savedMark, sidebarGlass, resizeBar, showSidebar, toastGlass)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let left = sidebarVisible ? min(sidebarWidth, w * 0.37) : 0
        sidebarGlass.isHidden = !sidebarVisible
        resizeBar.isHidden = !sidebarVisible
        sidebarGlass.place(8, 8, left - 11, h - 16)
        resizeBar.place(left - 4, 28, 7, h - 46)
        showSidebar.isHidden = sidebarVisible
        showSidebar.place(83, 13, 31, 30)
        let navigationX: CGFloat = sidebarVisible ? left + 11 : 121
        back.place(navigationX, 13, 28, 30)
        forward.place(navigationX + 29, 13, 28, 30)
        details.place(w - 49, 13, 32, 30)
        menuButton.place(w - 84, 13, 31, 30)
        star.place(w - 118, 13, 30, 30)
        let modeWidth: CGFloat = sourcePreview ? 147 : 107
        mode.place(w - 129 - modeWidth, 12, modeWidth, 32)
        mode.isHidden = !hasNote && !sourcePreview
        let x = navigationX + 72
        let usable = max(0, w - (mode.isHidden ? 135 : modeWidth + 145) - x)
        let sectionW =
            !section.stringValue.isEmpty && usable > 230
            ? min(usable * 0.4, ceil(section.intrinsicContentSize.width) + 5) : 0
        section.place(x, 20, sectionW, 18)
        section.isHidden = sectionW == 0
        separator.place(x + sectionW + 5, 19, 11, 19)
        separator.isHidden = section.isHidden
        let offset = sectionW > 0 ? sectionW + 23 : 0
        title.place(x + offset, 20, usable - offset, 18)
        let right: CGFloat = hasFile && inspectorVisible && w - left >= 738 ? min(255, max(208, (w - left) * 0.226)) : 0
        let changed = (inspector.isHidden != (right == 0))
        inspector.isHidden = right == 0
        inspector.place(w - right, 58, right, h - 105)
        if changed && right > 0 { inspector.rebuild() }
        details.contentTintColor = right > 0 ? .zircon : .mutedInk
        var y: CGFloat = 59
        let area = w - left - right
        toolbar.isHidden = !hasNote || !formatVisible
        if !toolbar.isHidden {
            toolbar.place(left, y, area, 45)
            y += 47
        }
        find.isHidden = !showFind || !editable
        if !find.isHidden {
            find.place(left + 29, y + 4, area - 58, 38)
            y += 47
        }
        page.place(left, y, area, h - y - 38)
        bottomLine.place(left + 19, h - 38, w - left - 39, 1)
        status.place(left + 29, h - 28, w - left - 200, 17)
        saved.alignment = .right
        saved.place(w - 164, h - 28, 140, 17)
        savedMark.place(w - 46 - ceil(saved.intrinsicContentSize.width), h - 30, 18, 20)
        let tw = min(area - 30, ceil(toast.intrinsicContentSize.width) + 38)
        toastGlass.place(left + (area - tw) / 2, h - 94, tw, 36)
    }

    func show(path: String, view: NSView? = nil, fileKind: FileKind, favorite: Bool) {
        viewer?.removeFromSuperview()
        viewer = view
        editable = view == nil
        editor.isHidden = !editable
        hasFile = !path.isEmpty
        star.isEnabled = hasFile
        details.isEnabled = hasFile
        hasNote = editable && fileKind == .markdown
        sourcePreview = path.supportsSourcePreview
        mode.setLabel(sourcePreview ? "Preview" : "Live", forSegment: 0)
        mode.setLabel(sourcePreview ? "Source" : "Raw", forSegment: 1)
        mode.setWidth(sourcePreview ? 68 : 46, forSegment: 0)
        mode.setWidth(sourcePreview ? 64 : 46, forSegment: 1)
        mode.toolTip = sourcePreview ? "Preview or edit source (⌘⇧E)" : "Live formatting or Markdown source (⌘⇧E)"
        if sourcePreview { mode.selectedSegment = editable ? 1 : 0 }
        if let view { view.pin(to: page) }
        showFind = false
        let file = Entry(path: path)
        title.stringValue = file.title
        section.stringValue = path.parentPath.replacingOccurrences(of: "/", with: "  ›  ")
        setStar(favorite)
        status.stringValue = editable ? "" : file.name
        savedMark.isHidden = !editable
        saved.stringValue = editable ? "Saved" : file.path.ext.uppercased()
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
        info.append(editor.large ? "Large file · Source" : hasNote ? "Markdown" : editor.path.ext.uppercased())
        status.stringValue = info.joined(separator: "    ·    ")
        mode.selectedSegment = editor.live ? 0 : 1
        inspector.updatePosition(r.location)
    }
    func saveStatus(_ value: String, symbolName: String = "checkmark.circle") {
        saved.stringValue = value
        savedMark.image = symbol(symbolName, 12)
        needsLayout = true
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
    func openFind() {
        guard editable else { return }
        showFind = true
        layoutSubtreeIfNeeded()
        find.start()
    }
    func closeFind() {
        showFind = false
        window?.makeFirstResponder(editor.text)
    }
}
