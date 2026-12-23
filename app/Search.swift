import AppKit

struct FileIcon: Codable, Equatable {
    let symbol: String
    let color: String
    var imagePNG: Data?
    static func fallback(_ entry: Entry) -> FileIcon {
        let kind = FileKind(entry.path)
        if entry.directory { return FileIcon(symbol: "folder", color: "crystal") }
        let color: String
        switch kind {
        case .image: color = "teal"
        case .video, .audio: color = "crystal"
        case .model: color = "blue"
        case .pdf: color = "red"
        default: color = "gray"
        }
        return FileIcon(symbol: kind.symbol, color: color)
    }
}

final class FileBadge: Panel {
    private static let images: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 256
        return cache
    }()
    private let pictogram = NSImageView()
    private let emoji = label("", 15)
    override init(frame: NSRect) {
        super.init(frame: frame)
        emoji.alignment = .center
        pictogram.pin(to: self)
        addSubview(emoji)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func apply(_ spec: FileIcon, size: CGFloat = 14) {
        if let data = spec.imagePNG, let image = Self.images.object(forKey: data as NSData) ?? NSImage(data: data) {
            Self.images.setObject(image, forKey: data as NSData)
            pictogram.contentTintColor = nil
            pictogram.image = image
            emoji.stringValue = ""
            return
        }
        pictogram.image = symbol(spec.symbol, size, weight: .regular)
        pictogram.contentTintColor = .named(spec.color)
        emoji.stringValue = pictogram.image == nil ? String(spec.symbol.prefix(1)) : ""
        emoji.font = .systemFont(ofSize: size + 1)
    }
    override func layout() {
        super.layout()
        emoji.place(-1, (bounds.height - 21) / 2, bounds.width + 2, 21)
    }
}

final class FileRow: NSTableCellView {
    let icon = FileBadge()
    let name = label("", 13, .regular, .ink)
    let info = label("", 11.5, .regular, .secondaryLabelColor)
    private var detail = false
    private var inset: CGFloat = 0
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        add(icon, name, info)
    }
    required init?(coder: NSCoder) { fatalError() }
    func display(_ entry: Entry, spec: FileIcon?, detail: Bool = false, selected: Bool = false) {
        self.detail = detail
        inset = detail ? 10 : 1
        icon.apply(spec ?? .fallback(entry), size: detail ? 15 : 14)
        name.stringValue = entry.title
        name.textColor = .labelColor
        name.font = .systemFont(ofSize: detail ? 13.5 : 13, weight: selected || detail ? .medium : .regular)
        info.isHidden = !detail
        info.stringValue = entry.snippet.isEmpty ? entry.path : entry.snippet
        toolTip = entry.path
        setAccessibilityLabel(entry.name)
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        icon.place(inset, (h - 21) / 2, 20, 21)
        name.place(inset + 27, detail ? h / 2 - 18 : (h - 17) / 2, w - inset - 31, 18)
        info.place(inset + 27, h / 2 + 2, w - inset - 33, 16)
    }
}

final class Results: Panel, NSTableViewDelegate, NSTableViewDataSource {
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let empty = label("", 13, .regular, .secondaryLabelColor)
    private var pending: DispatchWorkItem?
    private var generation = 0
    private var returnWhenReady = false
    var onEmptyReturn: (() -> Void)?
    var matches = [Entry]()
    var activated: ((Entry) -> Void)?
    var icon: ((String) -> FileIcon?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let column = NSTableColumn(identifier: .init("results"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 49
        table.intercellSpacing = .zero
        table.style = .inset
        table.floatsGroupRows = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.backgroundColor = .clear
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(openSelected)
        table.focusRingType = .none
        table.setAccessibilityLabel("Search results")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = table
        scroll.pin(to: self)
        empty.alignment = .center
        empty.usesSingleLineMode = false
        empty.maximumNumberOfLines = 3
        empty.lineBreakMode = .byWordWrapping
        addSubview(empty)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        empty.place(5, 26, bounds.width - 10, 54)
        table.sizeLastColumnToFit()
    }
    func discard() {
        pending?.cancel()
        pending = nil
        returnWhenReady = false
        generation += 1
    }
    func search(_ query: String, vault: Vault, names: Bool) {
        discard()
        let id = generation
        let job = DispatchWorkItem { [weak self] in
            let results = Result { try vault.search(query, names: names, limit: 150) }
            DispatchQueue.main.async {
                guard let self, self.generation == id else { return }
                self.pending = nil
                switch results {
                case .success(let list):
                    self.matches = list
                    self.empty.stringValue = list.isEmpty ? "No matches" : ""
                case .failure(let error):
                    self.matches = []
                    self.empty.stringValue = error.localizedDescription
                }
                self.table.reloadData()
                if !self.matches.isEmpty {
                    self.table.selectRowIndexes([0], byExtendingSelection: false)
                    self.table.scrollRowToVisible(0)
                }
                if self.returnWhenReady {
                    self.returnWhenReady = false
                    self.openSelected()
                }
            }
        }
        pending = job
        vault.searching.asyncAfter(deadline: .now() + 0.055, execute: job)
    }
    func select(_ offset: Int) {
        guard !matches.isEmpty else { return }
        let next = min(matches.count - 1, max(0, table.selectedRow + offset))
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }
    @objc func openSelected() {
        // Return during the debounce interval must use the latest query.
        if pending != nil {
            returnWhenReady = true
            return
        }
        let i = table.selectedRow
        if matches.indices.contains(i) { activated?(matches[i]) } else if matches.isEmpty { onEmptyReturn?() }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func refreshIcons() { table.reloadData() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("match")
        let v = (table.makeView(withIdentifier: id, owner: self) as? FileRow) ?? FileRow()
        v.identifier = id
        let item = matches[row]
        v.display(item, spec: icon?(item.path), detail: true)
        return v
    }
}

private final class SearchSheet: NSPanel {
    override var canBecomeKey: Bool { true }
    var acceptTarget: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) && event.keyCode == 36, let acceptTarget {
            acceptTarget()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class QuickOpen: NSObject, NSSearchFieldDelegate, NSWindowDelegate {
    private let panel = SearchSheet(
        contentRect: NSRect(x: 0, y: 0, width: 570, height: 426), styleMask: [.borderless], backing: .buffered,
        defer: false)
    private let field = NSSearchField()
    private let results = Results()
    private let tip = label("↑ ↓   Navigate        ↩   Select        esc   Cancel", 11.5, .medium, .secondaryLabelColor)
    private var vault: Vault?
    private var picked: ((String) -> Void)?
    private var allowTarget = false
    private var names = true

    override init() {
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        let glass = Glass(radius: 24)
        panel.contentView = glass
        let top = glass.content
        let divider = Panel(fill: .separatorColor)
        top.add(field, divider, results, tip)
        field.place(17, 16, 536, 35)
        field.controlSize = .large
        field.font = .systemFont(ofSize: 16)
        field.delegate = self
        divider.place(16, 61, 538, 1)
        results.place(11, 69, 548, 322)
        tip.place(23, 396, 525, 18)
        results.activated = { [weak self] entry in
            guard let self else { return }
            self.finish(self.allowTarget ? "/" + entry.path.wikiComponent : entry.path)
        }
        results.onEmptyReturn = { [weak self] in self?.panel.acceptTarget?() }
    }
    func show(
        in window: NSWindow, vault: Vault, prompt: String, allowTarget: Bool = false, names: Bool = true,
        choose: @escaping (String) -> Void
    ) {
        self.vault = vault
        picked = choose
        self.allowTarget = allowTarget
        panel.acceptTarget =
            allowTarget
            ? { [weak self] in
                if let self { self.finish(self.field.stringValue.trimmed) }
            } : nil
        self.names = names
        field.placeholderString = prompt
        field.stringValue = ""
        tip.stringValue =
            allowTarget
            ? "↑ ↓   Navigate       ↩   Select file       ⌘↩   Use typed target       esc   Cancel"
            : "↑ ↓   Navigate        ↩   Select        esc   Cancel"
        results.search("", vault: vault, names: names)
        let anchor = NSPoint(
            x: window.frame.midX - panel.frame.width / 2, y: window.frame.midY - panel.frame.height / 2 + 60)
        panel.setFrameOrigin(anchor)
        window.beginSheet(panel)
        panel.makeFirstResponder(field)
    }
    func dismiss() { finish(nil) }
    var hasKeyboardFocus: Bool { field.currentEditor() != nil }
    var resultCount: Int { results.matches.count }
    private func finish(_ path: String?) {
        let action = picked
        picked = nil
        results.discard()
        vault = nil
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
        if let path, !path.isEmpty { action?(path) }
    }
    func controlTextDidChange(_ obj: Notification) {
        if let vault { results.search(field.stringValue, vault: vault, names: names) }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): results.select(1)
        case #selector(NSResponder.moveUp(_:)): results.select(-1)
        case #selector(NSResponder.cancelOperation(_:)): finish(nil)
        case #selector(NSResponder.insertNewline(_:)):
            if allowTarget && (NSEvent.modifierFlags.contains(.command) || field.stringValue.contains("://")) {
                finish(field.stringValue.trimmed)
            } else {
                results.openSelected()
            }
        default: return false
        }
        return true
    }
}
