import AppKit

final class FormattingBar: Panel {
    private let glass = Glass(radius: 20, interactive: true)
    private let more = ActionButton("ellipsis", tip: "More formatting", size: 15)
    private let dot = Panel(fill: .systemYellow, radius: 1.5)
    private let separators = (0..<3).map { _ in Panel(fill: .separatorColor) }
    private let tools = FormattingTool.standard
    private(set) var buttons = [FormattingTool: ActionButton]()
    private var arrangement = FormattingLayout(tools: FormattingTool.standard)
    var highlight: ActionButton { buttons[.highlight]! }
    var widthButton: ActionButton { buttons[.width]! }
    var onLink: (() -> Void)?
    var onEmbed: (() -> Void)?
    var onWebsite: (() -> Void)?
    var onImport: (() -> Void)?
    weak var editor: SourceEditor?
    private lazy var width = widthAnchor.constraint(equalToConstant: arrangement.width)

    func fit(in available: CGFloat) {
        let next = FormattingLayout(tools: tools, available: max(48, floor(available)))
        if width.constant != next.width {
            width.constant = next.width
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        arrangement = next
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        for tool in FormattingTool.allCases {
            let button = makeButton(tool)
            button.run = { [weak self, weak button] in
                guard let self, let button else { return }
                if tool != .highlight, let menu = self.submenu(tool) {
                    menu.show(below: button)
                } else {
                    self.apply(tool)
                }
            }
            buttons[tool] = button
            glass.content.addSubview(button)
        }
        highlight.menu = colors()
        more.run = { [weak self] in
            if let self { self.moreMenu().show(below: self.more) }
        }
        glass.content.add(more, dot)
        for separator in separators { glass.content.addSubview(separator) }
        width.isActive = true
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func makeButton(_ tool: FormattingTool) -> ActionButton {
        if tool == .text {
            let button = ActionButton(title: "Text ", tip: tool.title, size: 12, weight: .medium)
            button.imagePosition = .imageTrailing
            button.image = symbol("chevron.down", 9, weight: .medium)
            return button
        }
        let tips: [FormattingTool: String] = [
            .bold: "Bold (⌘B)", .italic: "Italic (⌘I)", .code: "Inline code (⌘E)", .link: "Insert link (⌘K)",
            .highlight: "Highlight yellow (⇧⌘H). Right-click for colors.", .strike: "Strikethrough (⇧⌘X)",
            .attachment: "Embed a file, diagram or website", .list: "Bullet, numbered or checkbox list",
        ]
        let button = ActionButton(tool.symbol, tip: tips[tool] ?? tool.title, size: 14, color: .ink)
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
        let w = arrangement.width
        glass.place((bounds.width - w) / 2, (bounds.height - 40) / 2, w, 40)
        for (tool, button) in buttons {
            let slot = arrangement.slots.first { $0.tool == tool }
            button.isHidden = slot == nil
            if let slot { button.frame = slot.frame }
        }
        for (i, line) in separators.enumerated() {
            line.isHidden = i >= arrangement.separators.count
            if !line.isHidden { line.place(arrangement.separators[i], 11, 1, 18) }
        }
        more.frame = arrangement.more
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

    private func apply(_ tool: FormattingTool) {
        guard let editor else { return }
        switch tool {
        case .bold: editor.wrap("**")
        case .italic: editor.wrap("*")
        case .highlight: editor.highlight()
        case .strike: editor.wrap("~~")
        case .code: editor.wrap("`")
        case .superscript: editor.wrap("^")
        case .subscriptText: editor.wrap("~")
        case .link: onLink?()
        case .quote: editor.prefix("> ")
        case .table: editor.insertTable()
        case .callout: editor.insertCallout()
        case .codeBlock: editor.wrap("```\n", "\n```", placeholder: "code")
        case .divider: editor.insertBlock("---")
        case .text, .list, .attachment, .width: break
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
        case .attachment:
            menu.entry("Embed File…", "paperclip") { [weak self] in self?.onEmbed?() }
            menu.entry("Import and Embed…", "square.and.arrow.down") { [weak self] in self?.onImport?() }
            menu.entry("Mermaid Diagram…", "flowchart") { [weak self] in self?.editor?.insertDiagram() }
            menu.entry("Embed Website…", "globe") { [weak self] in self?.onWebsite?() }
        default: return nil
        }
        return menu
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
                item.image = symbol(tool.symbol)
                item.submenu = nested
            } else {
                menu.entry(title, tool.symbol) { [weak self] in self?.buttons[tool]?.run?() }
            }
        }
        return menu
    }
}
