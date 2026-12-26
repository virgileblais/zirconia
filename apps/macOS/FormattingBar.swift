import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

private final class ToolbarGap: Panel {
    let tool: FormattingTool
    var editing = false { didSet { needsDisplay = true } }

    init(_ tool: FormattingTool) {
        self.tool = tool
        super.init(frame: .zero)
        toolTip = tool.title + " — Drag to move or remove"
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(tool.title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        if tool == .separator {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.midX - 0.5, y: 6, width: 1, height: 18).fill()
        } else if editing {
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 5), xRadius: 4, yRadius: 4)
            outline.setLineDash([3, 2], count: 2, phase: 0)
            NSColor.tertiaryLabelColor.setStroke()
            outline.stroke()
        }
    }
}

func toolbarImage(_ tool: FormattingTool, size: CGFloat = 14, swatch: NSColor = .systemRed) -> NSImage? {
    guard tool == .textColor else { return symbol(tool.symbol, size) }
    let side = size + 4
    return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.ink]
        let letter = "A" as NSString
        let width = letter.size(withAttributes: attributes).width
        letter.draw(at: NSPoint(x: (side - width) / 2, y: 4 + font.descender), withAttributes: attributes)
        swatch.setFill()
        NSBezierPath(roundedRect: NSRect(x: 1, y: 0, width: rect.width - 2, height: 2.5), xRadius: 1, yRadius: 1)
            .fill()
        return true
    }
}

final class FormattingBar: Panel {
    private let glass = Glass(radius: FormattingLayout.height / 2)
    private let viewport = NSScrollView()
    private let track = Panel()
    private(set) var palette: ToolbarPalette?
    private let more = ActionButton("ellipsis", tip: "More formatting and toolbar customization", size: 15)
    private let dot = Panel(fill: .systemYellow, radius: 1.5)
    private var fonts: NSPopover?
    private let textWell = NSColorWell()
    private var colorRequest: (revision: Int, selection: NSRange, path: String)?
    private var gaps = [Int: ToolbarGap]()
    private let insertion = Panel(fill: .labelColor, radius: 1)
    private let removal = iconView("minus.circle.fill", .labelColor, 16)
    private var available: CGFloat = .greatestFiniteMagnitude
    private(set) var tools = FormattingTool.standard
    var onCustomize: (([String]) -> Void)?
    private(set) var buttons = [FormattingTool: ActionButton]()
    private var arrangement = FormattingLayout(tools: FormattingTool.standard)
    var highlight: ActionButton { buttons[.highlight]! }

    // NSToolbar handles secondary clicks before a custom item's subviews.
    // Test the entire visible slot, including the yellow swatch above it.
    func highlightMenu(at point: NSPoint) -> NSMenu? {
        guard highlight.isEnabled, !highlight.isHiddenOrHasHiddenAncestor,
            highlight.visibleRect.contains(highlight.convert(point, from: self))
        else { return nil }
        return highlight.menu
    }

    var widthButton: ActionButton { buttons[.width]! }
    var onLink: (() -> Void)?
    var onEmbed: (() -> Void)?
    var onWebsite: (() -> Void)?
    var onImport: (() -> Void)?
    weak var editor: SourceEditor?
    private lazy var width = widthAnchor.constraint(equalToConstant: arrangement.width)

    func fit(in available: CGFloat) {
        let available = max(48, floor(available))
        guard self.available != available || arrangement.tools != tools else { return }
        self.available = available
        arrange()
    }

    private func arrange() {
        // While customizing, every saved tool remains reachable, even when
        // the window is too narrow for the normal strip.
        arrangement = FormattingLayout(tools: tools, available: palette == nil ? available : .greatestFiniteMagnitude)
        let fittedWidth = min(available, arrangement.width)
        if width.constant != fittedWidth {
            width.constant = fittedWidth
            invalidateIntrinsicContentSize()
        }
        needsLayout = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        viewport.drawsBackground = false
        viewport.borderType = .noBorder
        viewport.automaticallyAdjustsContentInsets = false
        viewport.horizontalScrollElasticity = .none
        viewport.verticalScrollElasticity = .none
        viewport.contentView.clipsToBounds = true
        viewport.documentView = track
        viewport.pin(to: glass.content)
        registerForDraggedTypes([ToolbarTile.type])
        for tool in FormattingTool.allCases where !tool.isLayoutItem {
            let button = makeButton(tool)
            installDrag(on: button)
            button.setAccessibilityHelp("Drag to reorder. Drag out to remove.")
            button.run = { [weak self, weak button] in
                guard let self, let button else { return }
                if tool != .highlight, let menu = self.submenu(tool) {
                    menu.show(below: button)
                } else {
                    self.apply(tool)
                }
            }
            buttons[tool] = button
            track.addSubview(button)
        }
        highlight.menu = colors()
        more.run = { [weak self] in
            if let self { self.moreMenu().show(below: self.more) }
        }
        track.add(more, dot)
        rebuildGaps()
        insertion.isHidden = true
        removal.isHidden = true
        track.add(insertion, removal)
        width.isActive = true
        heightAnchor.constraint(equalToConstant: FormattingLayout.height).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func installDrag(on view: NSView) {
        let drag = NSPanGestureRecognizer(target: self, action: #selector(dragButton(_:)))
        drag.delaysPrimaryMouseButtonEvents = true
        view.addGestureRecognizer(drag)
    }

    private func rebuildGaps() {
        for gap in gaps.values { gap.removeFromSuperview() }
        gaps.removeAll()
        for (index, tool) in tools.enumerated() where tool.isLayoutItem {
            let gap = ToolbarGap(tool)
            installDrag(on: gap)
            gap.editing = palette != nil
            track.addSubview(gap, positioned: .below, relativeTo: nil)
            gaps[index] = gap
        }
    }

    func restore(_ saved: [String]?, version: Int = FormattingTool.layoutVersion) {
        setTools(FormattingTool.restore(saved, version: version), save: false)
    }

    private func setTools(_ order: [FormattingTool], save: Bool = true) {
        guard tools != order else { return }
        tools = order
        rebuildGaps()
        fit(in: available)
        needsLayout = true
        if save { onCustomize?(tools.map(\.rawValue)) }
    }

    // Only the pressed button participates in the gesture. A click still
    // reaches NSButton, and an interrupted gesture never changes the order.
    @objc private func dragButton(_ gesture: NSPanGestureRecognizer) {
        guard let button = gesture.view,
            let source = arrangement.slots.first(where: {
                $0.tool.isLayoutItem ? gaps[$0.index] === button : buttons[$0.tool] === button
            })
        else { return }
        let tool = source.tool
        let destination = destination(at: gesture.location(in: self))
        switch gesture.state {
        case .began, .changed:
            button.alphaValue = 0.25
            if tool == .highlight { dot.alphaValue = 0.25 }
            showInsertion(destination)
            removal.isHidden = destination != .remove
            if !removal.isHidden { removal.place(button.frame.midX - 10, 8, 20, 20) }
        default:
            button.alphaValue = 1
            dot.alphaValue = 1
            insertion.isHidden = true
            removal.isHidden = true
            if gesture.state == .ended { setTools(arrangement.placing(tool, moving: source.index, at: destination)) }
        }
    }

    func customize() {
        guard let window, window.attachedSheet == nil else { return }
        if let palette {
            palette.makeKeyAndOrderFront(nil)
            return
        }
        let panel = ToolbarPalette(for: self)
        palette = panel
        for gap in gaps.values { gap.editing = true }
        arrange()
        panel.present(below: window)
    }

    func didClose(_ panel: ToolbarPalette) {
        guard palette === panel else { return }
        palette = nil
        clearInsertion()
        for gap in gaps.values { gap.editing = false }
        viewport.contentView.scroll(to: .zero)
        arrange()
    }

    func restoreDefaults() {
        setTools(FormattingTool.standard)
        viewport.contentView.scroll(to: .zero)
    }

    func appendOrReveal(_ tool: FormattingTool) {
        if tool.isLayoutItem || !tools.contains(tool) {
            setTools(tools + [tool])
        }
        layoutSubtreeIfNeeded()
        if let slot = arrangement.slots.last(where: { $0.tool == tool }) {
            track.scrollToVisible(slot.frame.insetBy(dx: -6, dy: 0))
        }
    }

    private func destination(at point: NSPoint) -> FormattingLayout.Destination {
        guard bounds.insetBy(dx: -6, dy: -6).contains(point) else { return .remove }
        let clip = viewport.contentView
        let limit = max(0, track.bounds.width - clip.bounds.width)
        if palette != nil, limit > 0 {
            let step: CGFloat = point.x < 16 ? -10 : (point.x > bounds.maxX - 16 ? 10 : 0)
            let x = min(limit, max(0, clip.bounds.minX + step))
            if x != clip.bounds.minX { clip.scroll(to: NSPoint(x: x, y: 0)) }
        }
        return arrangement.destination(at: track.convert(point, from: self))
    }

    private func showInsertion(_ destination: FormattingLayout.Destination) {
        guard case .insert(let index) = destination else {
            clearInsertion()
            return
        }
        let x = index < arrangement.slots.count ? arrangement.slots[index].frame.minX : arrangement.more.minX
        insertion.place(x - 1, 7, 2, 22)
        insertion.isHidden = false
    }

    func clearInsertion() { insertion.isHidden = true }

    private func tile(from sender: NSDraggingInfo) -> ToolbarTile? {
        guard let palette, let tile = sender.draggingSource as? ToolbarTile,
            tile.window === palette, sender.draggingSourceOperationMask.contains(.copy)
        else { return nil }
        return tile
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard tile(from: sender) != nil else { return [] }
        let target = destination(at: convert(sender.draggingLocation, from: nil))
        showInsertion(target)
        return target == .remove ? [] : .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { clearInsertion() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { tile(from: sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearInsertion() }
        guard let tile = tile(from: sender) else { return false }
        return drop(tile.tool, at: convert(sender.draggingLocation, from: nil))
    }

    @discardableResult func drop(_ tool: FormattingTool, at point: NSPoint) -> Bool {
        guard palette != nil else { return false }
        let target = destination(at: point)
        guard target != .remove else { return false }
        setTools(arrangement.placing(tool, at: target))
        return true
    }

    private func makeButton(_ tool: FormattingTool) -> ActionButton {
        if tool == .text {
            // Use the same centered image cell as the neighboring glyphs.
            // A trailing-image button otherwise inherits the bezel's text inset.
            let button = ActionButton(tip: tool.title, color: .ink)
            let image = NSImage(size: NSSize(width: 42, height: 18), flipped: false) { rect in
                let label = "Text" as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]
                let y = (rect.height - label.size(withAttributes: attributes).height) / 2
                label.draw(at: NSPoint(x: 0, y: y), withAttributes: attributes)
                symbol("chevron.down", 9, weight: .medium)?.draw(in: NSRect(x: 31, y: 6, width: 10, height: 6))
                return true
            }
            image.isTemplate = true
            button.image = image
            return button
        }
        let tips: [FormattingTool: String] = [
            .underline: "Underline (⌘U)",
            .bold: "Bold (⌘B)", .italic: "Italic (⌘I)", .code: "Inline code (⌘E)", .link: "Insert link (⌘K)",
            .highlight: "Highlight yellow (⇧⌘H). Right-click for colors.", .strike: "Strikethrough (⇧⌘X)",
            .attachment: "Embed a file or website", .list: "Bullet, numbered or checkbox list",
            .mermaid: "Insert Mermaid Diagram",
        ]
        let button = ActionButton(tool.symbol, tip: tips[tool] ?? tool.title, size: 14, color: .ink)
        if tool == .textColor { button.image = toolbarImage(tool) }
        if tool == .list, let list = button.image, let chevron = symbol("chevron.down", 8, weight: .medium) {
            let image = NSImage(size: NSSize(width: 31, height: 18), flipped: false) { _ in
                list.draw(in: NSRect(x: 0, y: 2, width: 18, height: 14))
                chevron.draw(in: NSRect(x: 22, y: 6, width: 9, height: 6))
                return true
            }
            image.isTemplate = true
            button.image = image
        }
        return button
    }

    override func layout() {
        super.layout()
        let w = min(arrangement.width, bounds.width)
        glass.place((bounds.width - w) / 2, 0, w, FormattingLayout.height)
        track.place(0, 0, arrangement.width, FormattingLayout.height)
        let clip = viewport.contentView
        let maxOrigin = max(0, arrangement.width - w)
        if clip.bounds.minX > maxOrigin { clip.scroll(to: NSPoint(x: maxOrigin, y: 0)) }
        for (tool, button) in buttons {
            let slot = arrangement.slots.first { $0.tool == tool }
            button.isHidden = slot == nil
            if let slot { button.frame = slot.frame }
        }
        for (index, gap) in gaps {
            let slot = arrangement.slots.first { $0.index == index }
            gap.isHidden = slot == nil
            if let slot { gap.frame = slot.frame }
        }
        more.frame = arrangement.more
        dot.isHidden = highlight.isHidden
        dot.place(highlight.frame.midX - 7, 28, 14, 3)
    }

    func displayWidth(_ full: Bool) {
        let title = full ? "Use reading width" : "Use full page width"
        widthButton.toolTip = title
        widthButton.setAccessibilityLabel(title)
        widthButton.image = symbol(full ? "arrow.right.and.line.vertical.and.arrow.left" : "arrow.left.and.right", 14)
        widthButton.resting = full ? NSColor.zircon.withAlphaComponent(0.13) : nil
    }

    private func apply(_ tool: FormattingTool) {
        guard let editor else { return }
        switch tool {
        case .font: chooseFont()
        case .bold: editor.wrap("**")
        case .italic: editor.wrap("*")
        case .underline: editor.wrap("<u>", "</u>")
        case .highlight: editor.highlight()
        case .strike: editor.wrap("~~")
        case .code: editor.wrap("`")
        case .superscript: editor.wrap("^")
        case .subscriptText: editor.wrap("~")
        case .link: onLink?()
        case .quote: editor.prefix("> ")
        case .table: editor.insertTable()
        case .mermaid: editor.insertDiagram()
        case .callout: editor.insertCallout()
        case .codeBlock: editor.wrap("```\n", "\n```", placeholder: "code")
        case .divider: editor.insertBlock("---")
        case .text, .textColor, .list, .attachment, .width, .separator, .spacer: break
        }
    }

    func submenu(_ tool: FormattingTool) -> NSMenu? {
        let menu = NSMenu()
        switch tool {
        case .text:
            menu.entry("Paragraph", "text.alignleft") { [weak self] in self?.editor?.prefix("") }
            for i in 1...6 {
                menu.entry("Heading \(i)") { [weak self] in
                    self?.editor?.prefix(String(repeating: "#", count: i) + " ")
                }
            }
        case .list:
            menu.entry("Bullet List", "list.bullet") { [weak self] in self?.editor?.prefix("- ") }
            menu.entry("Numbered List", "list.number") { [weak self] in self?.editor?.prefix("1. ") }
            menu.entry("Checkbox List", "checklist") { [weak self] in self?.editor?.prefix("- [ ] ") }
        case .highlight: return colors()
        case .textColor:
            for (name, hex) in [
                ("Red", "#E04343"), ("Orange", "#E48413"), ("Yellow", "#D4A107"), ("Green", "#209A59"),
                ("Teal", "#128F97"), ("Blue", "#3478F6"), ("Purple", "#9856D4"), ("Pink", "#DF4C85"),
                ("Gray", "#808080"),
            ] {
                let entry = menu.entry(name) { [weak self] in self?.applyTextColor(hex) }
                entry.image = symbol("circle.fill", 13)?.withSymbolConfiguration(.init(paletteColors: [.named(hex)]))
            }
            menu.separator()
            menu.entry("Custom Color…", "eyedropper") { [weak self] in self?.chooseColor() }
            menu.entry("Use Default Text Color", "eraser") { [weak self] in self?.applyTextColor(nil) }
        case .attachment:
            menu.entry("Embed File…", "paperclip") { [weak self] in self?.onEmbed?() }
            menu.entry("Import and Embed…", "square.and.arrow.down") { [weak self] in self?.onImport?() }
            menu.entry("Embed Website…", "globe") { [weak self] in self?.onWebsite?() }
        default: return nil
        }
        return menu
    }

    private func chooseFont() {
        guard let editor, let button = buttons[.font] else { return }
        let anchor = button.isHiddenOrHasHiddenAncestor ? more : button
        let popover = NSPopover()
        let picker = FontPicker()
        let revision = editor.revision
        let selection = editor.sourceSelection
        picker.cancel = { [weak popover] in popover?.performClose(nil) }
        picker.choose = { [weak editor, weak popover] face in
            popover?.performClose(nil)
            guard let editor, editor.revision == revision, editor.sourceSelection == selection else { return }
            editor.fontFace(face)
        }
        popover.contentViewController = picker
        popover.behavior = .transient
        fonts?.performClose(nil)
        fonts = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func chooseColor() {
        guard let editor else { return }
        colorRequest = (editor.revision, editor.sourceSelection, editor.path)
        textWell.target = self
        textWell.action = #selector(applyColor)
        textWell.isContinuous = false
        textWell.activate(true)
        NSColorPanel.shared.orderFront(nil)
    }

    private func applyTextColor(_ hex: String?) {
        editor?.textColor(hex)
        buttons[.textColor]?.image = toolbarImage(.textColor, swatch: hex.map { NSColor.named($0) } ?? .ink)
    }

    @objc private func applyColor() {
        guard let request = colorRequest, let editor, editor.path == request.path, editor.revision == request.revision,
            editor.sourceSelection == request.selection, let color = textWell.color.usingColorSpace(.sRGB)
        else {
            textWell.deactivate()
            return
        }
        let hex = [color.redComponent, color.greenComponent, color.blueComponent].map {
            String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded()))
        }.joined()
        applyTextColor("#" + hex)
        colorRequest = (editor.revision, editor.sourceSelection, editor.path)
    }

    private func colors() -> NSMenu {
        let menu = NSMenu()
        for color in NSColor.colors {
            let entry = menu.entry(color.capitalized) { [weak self] in self?.editor?.highlight(color) }
            entry.image = symbol("circle.fill", 13)?.withSymbolConfiguration(
                .init(paletteColors: [NSColor.named(color)]))
        }
        menu.separator()
        menu.entry("Remove Highlight", "eraser") { [weak self] in self?.editor?.highlight(nil) }
        return menu
    }

    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        for tool in arrangement.overflow {
            let title = tool == .width ? widthButton.toolTip ?? tool.title : tool.title
            if let nested = submenu(tool) {
                let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
                item.image = tool == .textColor ? buttons[tool]?.image : toolbarImage(tool)
                item.submenu = nested
            } else {
                menu.entry(title, tool.symbol) { [weak self] in self?.buttons[tool]?.run?() }
            }
        }
        if menu.numberOfItems > 0 { menu.separator() }
        menu.entry("Customize Toolbar…", "slider.horizontal.3") { [weak self] in self?.customize() }
        return menu
    }
}
