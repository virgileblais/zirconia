import AppKit
import ZirconiaCore
import ZirconiaShared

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

private final class ResultTable: NSTableView {
    var context: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? context?(row) : nil
    }
}

final class Results: Panel, NSTableViewDelegate, NSTableViewDataSource {
    private let scroll = NSScrollView()
    private let table = ResultTable()
    private let empty = label("", 13, .regular, .secondaryLabelColor)
    let request = FileSearch()
    private let documents = FileSearch()
    var onEmptyReturn: (() -> Void)?
    private(set) var matches = [Entry]()
    var isPending: Bool { request.isPending || documents.isPending }
    var activated: ((Entry) -> Void)?
    var context: ((Entry) -> NSMenu?)?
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
        table.context = { [weak self] row in
            // Resolve the clicked row now. A slower body search or refresh
            // can change both the rows and the selection while a menu is up.
            guard let self, self.matches.indices.contains(row) else { return nil }
            return self.context?(self.matches[row])
        }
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
        empty.isHidden = true
        request.onChange = { [weak self] in self?.reload() }
        request.onReturn = { [weak self] in self?.activateSelection() }
        documents.onChange = { [weak self] in self?.reload() }
        documents.onReturn = { [weak self] in self?.activateSelection() }
    }
    required init?(coder: NSCoder) { fatalError() }
    // Quick Open publishes the fast filename list first. Keep link pickers
    // filename-only, and use the recent-file list for an empty query.
    func searchFiles(_ text: String, vault: Vault, includeContents: Bool) {
        let query = text.trimmed
        request.search(query, vault: vault, scope: includeContents ? .quickOpen : .names)
        if includeContents && !query.isEmpty {
            documents.search(query, vault: vault, scope: .contents)
        } else {
            documents.discard()
        }
    }
    func refresh() {
        request.refresh()
        documents.refresh()
    }
    func discard() {
        request.discard()
        documents.discard()
    }
    override func layout() {
        super.layout()
        empty.place(5, 26, bounds.width - 10, 54)
        table.sizeLastColumnToFit()
    }
    private func reload() {
        let selection = table.selectedRow
        let selectedPath = matches.indices.contains(selection) ? matches[selection].path : nil
        matches = request.matches
        var message = request.message
        // Wait for the initial filename ranking, but keep content hits visible
        // during later refreshes of that same query as the index fills.
        if request.hasResponse, let query = documents.query, query == request.query {
            // A file can match both its name and its body. Appending new paths
            // keeps the selected filename stable as slower previews arrive.
            var seen = Set(matches.map(\.path))
            for hit in documents.matches where seen.insert(hit.path).inserted { matches.append(hit) }
            if matches.isEmpty { message = documents.message }
        }
        empty.stringValue = message
        empty.isHidden = !matches.isEmpty || message.isEmpty
        table.deselectAll(nil)
        table.reloadData()
        if matches.isEmpty {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            let row = selectedPath.flatMap { path in matches.firstIndex { $0.path == path } } ?? 0
            table.selectRowIndexes([row], byExtendingSelection: false)
            if selection != row { table.scrollRowToVisible(row) }
        }
        needsLayout = true
    }
    func select(_ offset: Int) {
        guard !matches.isEmpty else { return }
        let next = min(matches.count - 1, max(0, table.selectedRow + offset))
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }
    @objc func openSelected() { request.accept() }
    private func activateSelection() {
        let i = table.selectedRow
        if matches.indices.contains(i) {
            activated?(matches[i])
        } else if documents.isPending {
            documents.accept()
        } else if matches.isEmpty {
            onEmptyReturn?()
        }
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
    let results = Results()
    private let tip = label("↑ ↓   Navigate        ↩   Select        esc   Cancel", 11.5, .medium, .secondaryLabelColor)
    private var vault: Vault?
    private var picked: ((String, String?) -> Void)?
    private var allowTarget = false
    var revealFolder: ((String) -> Void)?
    var resultMenu: ((Entry) -> NSMenu?)?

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
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        divider.place(16, 61, 538, 1)
        results.place(11, 69, 548, 322)
        tip.place(23, 396, 525, 18)
        results.activated = { [weak self] entry in
            guard let self else { return }
            if entry.directory {
                self.dismiss()
                self.revealFolder?(entry.path)
                return
            }
            self.finish(
                self.allowTarget ? "/" + entry.path.wikiComponent : entry.path,
                match: entry.target.isEmpty ? nil : entry.target)
        }
        results.onEmptyReturn = { [weak self] in self?.panel.acceptTarget?() }
        results.context = { [weak self] entry in
            guard let self, !self.allowTarget else { return nil }
            return self.resultMenu?(entry)
        }
    }
    func show(
        in window: NSWindow, vault: Vault, prompt: String, allowTarget: Bool = false,
        choose: @escaping (String, String?) -> Void
    ) {
        self.vault = vault
        picked = choose
        self.allowTarget = allowTarget
        panel.acceptTarget =
            allowTarget
            ? { [weak self] in
                if let self { self.finish(self.field.liveValue.trimmed) }
            } : nil
        field.placeholderString = prompt
        field.stringValue = ""
        tip.stringValue =
            allowTarget
            ? "↑ ↓   Navigate       ↩   Select file       ⌘↩   Use typed target       esc   Cancel"
            : "↑ ↓   Navigate        ↩   Select        esc   Cancel"
        search("")
        let anchor = NSPoint(
            x: window.frame.midX - panel.frame.width / 2, y: window.frame.midY - panel.frame.height / 2 + 60)
        panel.setFrameOrigin(anchor)
        window.beginSheet(panel)
        panel.makeFirstResponder(field)
    }
    private func search(_ text: String) {
        if let vault { results.searchFiles(text, vault: vault, includeContents: !allowTarget) }
    }
    func dismiss() { finish(nil) }
    func refreshSearch() { results.refresh() }
    var hasKeyboardFocus: Bool { field.currentEditor() != nil }
    var resultCount: Int { results.matches.count }
    private func finish(_ path: String?, match: String? = nil) {
        let action = picked
        picked = nil
        results.discard()
        vault = nil
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
        if let path, !path.isEmpty { action?(path, match) }
    }
    func controlTextDidBeginEditing(_ obj: Notification) { preparePatternInput(field) }
    func controlTextDidChange(_ obj: Notification) {
        search(field.liveValue)
    }
    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender.liveValue.isEmpty { search("") }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown(_:)): results.select(1)
        case #selector(NSResponder.moveUp(_:)): results.select(-1)
        case #selector(NSResponder.cancelOperation(_:)): finish(nil)
        case #selector(NSResponder.insertNewline(_:)):
            if allowTarget
                && (NSEvent.modifierFlags.contains(.command) || MediaTarget.externalURL(textView.string) != nil)
            {
                finish(textView.string.trimmed)
            } else {
                search(textView.string)
                results.openSelected()
            }
        default: return false
        }
        return true
    }
}
