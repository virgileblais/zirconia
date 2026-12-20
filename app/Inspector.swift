import AppKit

private final class InspectorRow: HoverPanel {
    let name = label("", 12.5, .regular, .mutedInk)
    let mark = NSImageView()
    var indent: CGFloat = 0
    var tap: (() -> Void)?
    var actions: (() -> NSMenu)?
    var selected = false { didSet { hoverChanged() } }
    var prefix: String?
    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = 7
        add(name, mark)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        mark.place(7 + indent, (bounds.height - 17) / 2, 17, 17)
        let x = indent + (mark.image == nil ? 8 : 31)
        name.place(x, (bounds.height - 17) / 2, bounds.width - x - 6, 18)
    }
    override func resetCursorRects() { if tap != nil { addCursorRect(bounds, cursor: .pointingHand) } }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { tap?() }
    override func menu(for event: NSEvent) -> NSMenu? { actions?() ?? super.menu(for: event) }
    override func hoverChanged() {
        fill =
            selected
            ? NSColor.zircon.withAlphaComponent(0.08)
            : hovered && tap != nil ? NSColor.labelColor.withAlphaComponent(0.055) : nil
        name.textColor = selected ? .zircon : .mutedInk
        mark.contentTintColor = selected ? .zircon : .secondaryLabelColor
    }
}

final class Inspector: Panel {
    private let scroll = NSScrollView()
    private let inside = Panel()
    private let divider = Panel(fill: .hairline)
    private var activeRows = [(Int, InspectorRow)]()
    private var previousWidth: CGFloat = 0
    private var selectedLocation = 0
    private var path = ""
    private var links = [Entry]()
    private var refreshing: DispatchWorkItem?
    weak var editor: SourceEditor?
    var onOpen: ((String) -> Void)?
    var onProperty: ((Property?) -> Void)?
    var onSearch: ((String) -> Void)?
    var onFold: ((Heading) -> Void)?
    var onAnchor: ((Heading) -> Void)?
    var onBacklink: ((Entry) -> Void)?
    var onIcon: (() -> Void)?
    var icon: FileIcon?
    private var directory: Vault?
    private var isNote = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = inside
        add(scroll, divider)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        divider.place(0, 7, 1, bounds.height - 14)
        scroll.place(6, 0, bounds.width - 12, bounds.height)
        if abs(previousWidth - bounds.width) > 0.5 {
            previousWidth = bounds.width
            rebuild()
        }
    }
    func show(path: String, vault: Vault, note: Bool) {
        self.path = path
        self.directory = vault
        isNote = note
        selectedLocation = 0
        links = []
        scroll.contentView.scroll(to: .zero)
        rebuild()
        refreshLinks()
    }
    func refreshLinks() {
        guard let vault = directory, !path.isEmpty else { return }
        refreshing?.cancel()
        let file = path
        let work = DispatchWorkItem { [weak self] in
            let linked = (try? vault.backlinks(file)) ?? []
            DispatchQueue.main.async {
                guard let self, self.directory === vault && self.path == file else { return }
                self.links = linked
                self.rebuild()
            }
        }
        refreshing = work
        vault.searching.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    func updatePosition(_ location: Int) {
        selectedLocation = location
        let selected = activeRows.lastIndex { $0.0 <= location } ?? 0
        for (index, pair) in activeRows.enumerated() where pair.1.selected != (index == selected) {
            pair.1.selected = index == selected
        }
    }

    func rebuild() {
        guard !isHidden && !path.isEmpty && bounds.width > 0 else { return }
        inside.dismissSubviews()
        activeRows.removeAll()
        let width = max(100, scroll.contentSize.width)
        let left: CGFloat = 12
        let lineWidth = width - 2 * left
        var y: CGFloat = 12
        func section(_ name: String, _ icon: String? = nil, tip: String = "", action: (() -> Void)? = nil) {
            if y > 12 {
                let rule = Panel(fill: .hairline)
                rule.place(left + 6, y + 12, lineWidth - 12, 1)
                inside.addSubview(rule)
                y += 27
            }
            let heading = label(name, 13, .semibold, .ink)
            heading.place(left + 7, y + 5, lineWidth - 37, 18)
            inside.addSubview(heading)
            if let icon {
                let b = ActionButton(
                    icon, tip: tip, size: 12, weight: .medium, color: .secondaryLabelColor, action: action)
                b.place(width - left - 25, y, 25, 25)
                inside.addSubview(b)
            }
            y += 33
        }
        func row(
            _ title: String, icon: String? = nil, detail: String? = nil, indent: CGFloat = 0,
            click: (() -> Void)? = nil
        ) -> InspectorRow {
            let r = InspectorRow()
            r.name.stringValue = title
            r.tap = click
            r.indent = indent
            if let icon { r.mark.image = symbol(icon, 12) }
            r.mark.contentTintColor = .secondaryLabelColor
            if click == nil { r.name.textColor = .tertiaryLabelColor }
            r.toolTip = detail ?? title
            r.place(left, y, lineWidth, 28)
            r.setAccessibilityLabel(title)
            inside.addSubview(r)
            y += 28
            return r
        }
        if isNote, let editor {
            let snapshot = editor.model
            section(
                "Outline", "arrow.up.and.down.text.horizontal", tip: editor.folds.isEmpty ? "Fold all" : "Unfold all"
            ) { [weak editor] in
                if let editor { editor.foldAll(editor.folds.isEmpty) }
            }
            if snapshot.headings.isEmpty { _ = row("No headings") }
            let base = snapshot.headings.map(\.level).min() ?? 1
            for heading in snapshot.headings.prefix(250) {
                let nested = CGFloat(min(4, heading.level - base))
                let line = row(heading.title, indent: 17 + 12 * nested) { [weak self] in self?.onAnchor?(heading) }
                if heading.level == base { line.name.font = .systemFont(ofSize: 12.5, weight: .medium) }
                let folded = editor.folds.contains(heading.start)
                let button = ActionButton(
                    folded ? "chevron.right" : "chevron.down", tip: folded ? "Expand section" : "Fold section",
                    size: 9, weight: .medium, color: .secondaryLabelColor
                ) { [weak self] in self?.onFold?(heading) }
                button.place(left + 2 + 12 * nested, y - 25, 20, 21)
                inside.addSubview(button)
                activeRows.append((heading.start, line))
            }
            updatePosition(selectedLocation)
            section("Properties", "plus", tip: "Add property") { [weak self] in self?.onProperty?(nil) }
            if snapshot.fields.isEmpty {
                _ = row("Add a property", icon: "plus.circle") { [weak self] in self?.onProperty?(nil) }
            }
            for f in snapshot.fields {
                let container = row("", detail: "\(f.key) · \(f.value)\nRight-click to find related notes.") {
                    [weak self] in self?.onProperty?(f)
                }
                let name = label(f.key.prefix(1).uppercased() + f.key.dropFirst(), 12, .regular, .mutedInk)
                let isTags = f.key.lowercased() == "tags"
                let value = f.value.trimmingCharacters(in: CharacterSet(charactersIn: "[]\"'"))
                container.actions = { [weak self] in
                    let menu = NSMenu()
                    menu.entry("Edit Property…", "pencil") { [weak self] in self?.onProperty?(f) }
                    menu.separator()
                    if isTags || f.key.lowercased() == "tag" {
                        for part in value.split(separator: ",").prefix(32) {
                            let tag = String(part).trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "#\"'"))
                            if tag.isEmpty { continue }
                            menu.entry("Find #\(tag)", "number") { [weak self] in self?.onSearch?("tag:" + tag) }
                        }
                    } else if !f.complex {
                        menu.entry("Find Notes with This Value", "magnifyingglass") { [weak self] in
                            self?.onSearch?("property:\(f.key)=\(value)")
                        }
                    }
                    menu.entry("Find Notes with This Property", "list.bullet") { [weak self] in
                        self?.onSearch?("property:" + f.key)
                    }
                    return menu
                }
                let chip = label(value, 12, .medium, isTags ? .zircon : .ink)
                let labelWidth = min(76, lineWidth * 0.37)
                name.place(8, 6, labelWidth, 17)
                chip.place(10 + labelWidth, 6, lineWidth - labelWidth - 14, 18)
                container.add(name, chip)
            }
            var targets = Set<String>()
            let outgoing = snapshot.links.filter { !$0.embed && targets.insert($0.target).inserted }
            section("Outgoing links")
            if outgoing.isEmpty { _ = row("No links yet") }
            for link in outgoing.prefix(80) {
                let remote = MediaTarget(link.target).isRemote
                let name = link.label.isEmpty ? link.target : link.label
                _ = row(name, icon: remote ? "arrow.up.right.square" : "link", detail: link.target) { [weak self] in
                    self?.onOpen?(link.target)
                }
            }
        } else {
            section("File details")
            let item = Entry(path: path)
            _ = row(item.name, icon: FileKind(path).symbol)
            if let url = directory?.url(path),
                let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            {
                if let n = info.fileSize {
                    _ = row(
                        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file), icon: "internaldrive")
                }
                if let d = info.contentModificationDate {
                    _ = row(d.formatted(date: .abbreviated, time: .shortened), icon: "clock")
                }
            }
            _ = row("Change icon", icon: "paintpalette") { [weak self] in self?.onIcon?() }
        }
        section("Backlinks" + (links.isEmpty ? "" : "  \(links.count)"))
        if links.isEmpty { _ = row("No incoming links") }
        for link in links {
            _ = row(link.title, icon: "arrow.turn.down.right", detail: link.path) { [weak self] in
                self?.onBacklink?(link)
            }
        }
        inside.setFrameSize(NSSize(width: width, height: max(scroll.contentSize.height, y + 25)))
    }
}
