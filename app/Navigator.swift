import AppKit

private final class TreeNode: NSObject {
    let entry: Entry
    var children: [TreeNode]?
    var lookup = [String: TreeNode]()
    var loading = false
    var invalidated = false
    init(_ entry: Entry) { self.entry = entry }
}

private final class FileOutline: NSOutlineView {
    var openTab: ((String) -> Void)?
    private func tryOpenTab(_ event: NSEvent) -> Bool {
        let i = row(at: convert(event.locationInWindow, from: nil))
        guard i >= 0, let entry = (item(atRow: i) as? TreeNode)?.entry, !entry.directory else { return false }
        openTab?(entry.path)
        return true
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) && tryOpenTab(event) { return }
        super.mouseDown(with: event)
    }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 && tryOpenTab(event) { return }
        super.otherMouseDown(with: event)
    }
    var context: ((Entry?) -> NSMenu?)?
    var onKey: ((UInt16) -> Bool)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let i = row(at: convert(event.locationInWindow, from: nil))
        return context?((item(atRow: i) as? TreeNode)?.entry)
    }
    override func keyDown(with event: NSEvent) {
        if onKey?(event.keyCode) != true { super.keyDown(with: event) }
    }
}

final class Navigator: Panel, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    private let brand = NSImageView()
    private let folder = label("Zirconia", 15, .semibold, .ink)
    let toggle = ActionButton("sidebar.left", tip: "Hide sidebar (⌘⌥S)", size: 16, color: .mutedInk)
    let newNote = ActionButton("square.and.pencil", tip: "New note (⌘N)", size: 16, color: .ink)
    private let search = NSTextField()
    private let magnifier = iconView("magnifyingglass", .mutedInk, 12)
    private let clear = ActionButton("xmark.circle.fill", tip: "Clear search", size: 12, color: .secondaryLabelColor)
    private let searchWell = Panel(fill: .adaptive(0xffffff, 0x303034), radius: 12, stroke: .hairline)
    private let favoritesTitle = label("Favorites", 12, .semibold, .mutedInk)
    private let favoritesView = Panel()
    private let filesTitle = label("Files", 12, .semibold, .mutedInk)
    let newFolder = ActionButton("folder.badge.plus", tip: "New folder (⌘⇧N)", size: 13, color: .mutedInk)
    private let collapse = ActionButton(
        "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left", tip: "Collapse all folders", size: 12,
        color: .mutedInk)
    private let line = Panel(fill: NSColor.separatorColor.withAlphaComponent(0.42))
    let settings = ActionButton("ellipsis.circle", tip: "Folder options", size: 15, color: .mutedInk)
    let open = ActionButton("folder", tip: "Open folder (⌘O)", size: 15, color: .mutedInk)
    private let status = label("", 11.5, .regular, .mutedInk)
    private let tree = FileOutline()
    private let scroll = NSScrollView()
    private let results = Results()
    private let empty = label("", 12, .regular, .secondaryLabelColor)
    private let queue = DispatchQueue(label: "Zirconia.folders", qos: .userInitiated)
    private var root = TreeNode(Entry(path: "", directory: true))
    private var vault: Vault?
    private var current = ""
    private var expand = Set<String>()
    private var revealing = false
    var openItem: ((String) -> Void)?
    var openTab: ((String) -> Void)?
    var context: ((Entry?) -> NSMenu?)?
    var onSearchEnd: (() -> Void)?
    var icons = [String: FileIcon]() {
        didSet {
            tree.reloadData()
            setupFavorites()
        }
    }
    var favorites = [String]() { didSet { setupFavorites() } }
    var selectedFolder: String {
        if let item = (tree.item(atRow: tree.selectedRow) as? TreeNode)?.entry, item.directory { return item.path }
        return current.parentPath
    }
    var expandedPaths: [String] { Array(expand) }
    var searchTerm: String {
        let term = search.stringValue.trimmed
        let lower = term.lowercased()
        if lower.hasPrefix("tag:") { return String(term.dropFirst(4)).trimmed }
        if lower.hasPrefix("property:") {
            let parts = term.dropFirst(9).split(separator: "=", maxSplits: 1)
            return parts.last.map { String($0).trimmed } ?? ""
        }
        if term.hasPrefix("#") { return String(term.dropFirst()) }
        return term
    }
    var resultCount: Int { results.matches.count }
    var displayedFileCount: Int { tree.numberOfRows }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        brand.image =
            Bundle.main.url(forResource: "Zirconia", withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
            ?? NSApp.applicationIconImage
        brand.imageScaling = .scaleProportionallyDown
        folder.alignment = .left
        collapse.run = { [weak self] in self?.collapseAll() }
        search.isBezeled = false
        search.isBordered = false
        search.drawsBackground = false
        search.textColor = .ink
        search.placeholderAttributedString = NSAttributedString(
            string: "Search folder", attributes: [.foregroundColor: NSColor.mutedInk])
        search.delegate = self
        search.focusRingType = .none
        search.controlSize = .regular
        search.usesSingleLineMode = true
        search.cell?.isScrollable = true
        search.font = .systemFont(ofSize: 13)
        clear.run = { [weak self] in self?.endSearch(restoreFocus: true) }
        search.setAccessibilityLabel("Search folder")
        search.toolTip = "Search for words, phrases, or #tags"
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 80
        tree.addTableColumn(column)
        tree.outlineTableColumn = column
        tree.style = .plain
        tree.headerView = nil
        tree.backgroundColor = .clear
        tree.focusRingType = .none
        tree.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tree.indentationPerLevel = 14
        tree.intercellSpacing = .zero
        tree.rowHeight = 30
        tree.autosaveExpandedItems = false
        tree.dataSource = self
        tree.delegate = self
        tree.target = self
        tree.action = #selector(pick)
        tree.context = { [weak self] in self?.context?($0) }
        tree.openTab = { [weak self] in self?.openTab?($0) }
        tree.setAccessibilityLabel("Files")
        tree.onKey = { [weak self] code in
            guard code == 36 || code == 76 else { return false }
            self?.pick()
            return true
        }
        scroll.documentView = tree
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        empty.alignment = .center
        results.isHidden = true
        results.icon = { [weak self] in self?.icons[$0] }
        results.activated = { [weak self] entry in self?.openItem?(entry.path) }
        add(
            brand, folder, toggle, newNote, searchWell, magnifier, search, clear, favoritesTitle,
            favoritesView, filesTitle,
            collapse, newFolder, scroll, empty, results, line, open, status, settings)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        toggle.place(w - 43, 7, 31, 30)
        brand.place(11, 46, 35, 35)
        folder.place(50, 53, w - 97, 21)
        newNote.place(w - 43, 48, 31, 30)
        searchWell.place(15, 92, w - 30, 30)
        magnifier.place(23, 97, 17, 19)
        search.place(44, 99, w - 87, 19)
        clear.place(w - 40, 96, 22, 22)
        clear.isHidden = search.stringValue.isEmpty
        let active = !search.stringValue.trimmed.isEmpty
        let pinned = !favorites.isEmpty && !active
        favoritesTitle.isHidden = !pinned
        favoritesView.isHidden = !pinned
        favoritesTitle.place(21, 141, w - 35, 18)
        let pinnedHeight = CGFloat(min(favorites.count, 5) * 30)
        favoritesView.place(11, 165, w - 22, pinnedHeight)
        for (i, row) in favoritesView.subviews.enumerated() { row.place(0, CGFloat(i) * 30, w - 22, 29) }
        let top: CGFloat = pinned ? 182 + pinnedHeight : 140
        filesTitle.stringValue = active ? "Search results" : "Files"
        filesTitle.place(21, top, w - 94, 18)
        newFolder.place(w - 68, top - 5, 26, 26)
        collapse.place(w - 39, top - 5, 26, 26)
        collapse.isHidden = active
        newFolder.isHidden = active
        let y = top + 25
        scroll.place(8, y, w - 16, h - y - 51)
        tree.tableColumns[0].width = max(40, scroll.contentSize.width)
        scroll.isHidden = active
        empty.place(12, y + 18, w - 24, 20)
        empty.isHidden = active || empty.stringValue.isEmpty
        results.isHidden = !active
        results.frame = scroll.frame
        line.place(14, h - 48, w - 28, 1)
        open.place(12, h - 39, 28, 28)
        status.place(46, h - 33, w - 92, 17)
        settings.place(w - 42, h - 39, 28, 28)
    }
    private func setupFavorites() {
        favoritesView.dismissSubviews()
        for (i, path) in favorites.prefix(5).enumerated() {
            let file = Entry(path: path)
            let row = ActionButton(tip: path)
            let badge = FileBadge()
            badge.apply(icons[path] ?? .fallback(file))
            badge.place(9, 4, 21, 21)
            row.title = "           " + file.title
            row.font = .systemFont(ofSize: 13)
            row.alignment = .left
            row.run = { [weak self] in self?.openItem?(path) }
            row.setAccessibilityLabel(file.title)
            row.addSubview(badge)
            row.menu = context?(file)
            favoritesView.addSubview(row)
            row.place(0, CGFloat(i) * 30, favoritesView.bounds.width, 29)
        }
        needsLayout = true
    }

    func use(_ vault: Vault, expanded: [String]) {
        self.vault = vault
        results.discard()
        folder.stringValue = vault.root.lastPathComponent
        folder.toolTip = vault.root.path
        current = ""
        expand = Set(expanded)
        search.stringValue = ""
        root = TreeNode(Entry(path: "", directory: true))
        tree.reloadData()
        status.stringValue = "Reading folder…"
        refreshRoot()
        needsLayout = true
    }
    func expandFolders(_ paths: [String]) {
        expand.formUnion(paths)
        for path in paths {
            if let node = find(path) { tree.expandItem(node) }
        }
    }

    func showStatus(_ state: IndexState) {
        status.stringValue = state.busy ? "Indexing \(state.visited.formatted())…" : "\(state.total.formatted()) files"
        status.toolTip = "\(state.indexed) indexed · \(state.deferred) cloud-only · \(state.failed) unreadable"
        if state.failed > 0 { status.stringValue += "  ·  \(state.failed) skipped" }
        if !state.busy { refreshSearch() }
    }
    func showError(_ error: Error) {
        status.stringValue = "Index unavailable"
        status.toolTip = error.localizedDescription
    }
    func refreshRoot() {
        if root.children == nil { empty.stringValue = "Loading…" }
        request(root)
    }
    func refreshFolders(for paths: [String]) {
        // A regular save changes the search index, not the directory listing.
        // Don't enumerate a 100k-file folder or rebuild the outline on every edit.
        guard let vault else { return }
        let loadedRoot = root
        queue.async { [weak self, weak loadedRoot] in
            let existence = paths.map { ($0, FileManager.default.fileExists(atPath: vault.url($0).path)) }
            DispatchQueue.main.async {
                guard let self, self.root === loadedRoot else { return }
                var parents = Set<String>()
                for (path, exists) in existence {
                    let parent = path.parentPath
                    guard !parents.contains(parent), let node = self.find(parent), node.children != nil else {
                        continue
                    }
                    if (node.lookup[path] != nil) != exists { parents.insert(parent) }
                }
                for path in parents {
                    if let node = self.find(path) { self.request(node) }
                }
            }
        }
    }
    private func find(_ path: String) -> TreeNode? {
        var node = root
        var component = ""
        for name in path.split(separator: "/") {
            component = component.isEmpty ? String(name) : component + "/" + name
            guard let child = node.lookup[component] else { return nil }
            node = child
        }
        return node
    }
    private func request(_ node: TreeNode) {
        guard let vault else { return }
        if node.loading {
            node.invalidated = true
            return
        }
        node.loading = true
        let path = node.entry.path
        let old = node.lookup
        queue.async { [weak self, weak node] in
            let loaded = Result { () throws -> ([TreeNode], [String: TreeNode], [TreeNode]) in
                let entries = try vault.entries(in: path)
                var index = [String: TreeNode](minimumCapacity: entries.count)
                var folders = [TreeNode]()
                let items = entries.map { entry in
                    let found = old[entry.path]
                    let child = (found?.entry.directory == entry.directory ? found : nil) ?? TreeNode(entry)
                    index[entry.path] = child
                    if entry.directory { folders.append(child) }
                    return child
                }
                return (items, index, folders)
            }
            DispatchQueue.main.async {
                guard let self, let node, self.vault === vault else { return }
                node.loading = false
                switch loaded {
                case .success((let items, let index, let folders)):
                    let timing = PerformanceTrace()
                    node.lookup = index
                    node.children = items
                    if node === self.root {
                        self.empty.stringValue = items.isEmpty ? "No files in this folder" : ""
                        self.tree.reloadData()
                    } else {
                        self.tree.reloadItem(node, reloadChildren: true)
                    }
                    timing.mark("Reload outline")
                    for child in folders where self.expand.contains(child.entry.path) {
                        self.tree.expandItem(child)
                    }
                    if !self.current.isEmpty { self.selectCurrent(scroll: self.revealing) }
                    timing.mark("Reveal current file")
                case .failure(let e): self.empty.stringValue = e.localizedDescription
                }
                self.needsLayout = true
                if node.invalidated {
                    node.invalidated = false
                    self.request(node)
                }
            }
        }
    }

    func select(_ path: String, reveal: Bool = true) {
        let old = current
        current = path
        if old != path {
            let visible = tree.rows(in: tree.visibleRect)
            if visible.location != NSNotFound {
                for row in visible.location..<visible.end {
                    guard let file = (tree.item(atRow: row) as? TreeNode)?.entry,
                        file.path == old || file.path == path,
                        let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileRow
                    else { continue }
                    cell.display(file, spec: icons[file.path], selected: file.path == current)
                }
            }
        }
        revealing = reveal
        if reveal { endSearch(restoreFocus: false) }
        selectCurrent(scroll: reveal)
    }
    private func selectCurrent(scroll: Bool) {
        var node = root
        var component = ""
        for name in current.split(separator: "/") {
            component = component.isEmpty ? String(name) : component + "/" + name
            guard let next = node.lookup[component] else { return }
            if next.entry.directory && !tree.isItemExpanded(next) {
                if !scroll { return }
                tree.expandItem(next)
            }
            node = next
        }
        guard node !== root else { return }
        let row = tree.row(forItem: node)
        if row >= 0 {
            tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if scroll { tree.scrollRowToVisible(row) }
            revealing = false
        }
    }

    func collapseAll() {
        expand.removeAll()
        tree.collapseItem(nil, collapseChildren: true)
    }
    @objc private func pick() {
        guard let node = tree.item(atRow: tree.selectedRow) as? TreeNode else { return }
        if node.entry.directory {
            if tree.isItemExpanded(node) { tree.collapseItem(node) } else { tree.expandItem(node) }
        } else {
            openItem?(node.entry.path)
        }
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? TreeNode) ?? root).children?.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? TreeNode) ?? root).children![index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? TreeNode)?.entry.directory == true
    }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { SelectionRow() }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TreeNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("file")
        let v = (tree.makeView(withIdentifier: id, owner: self) as? FileRow) ?? FileRow()
        v.identifier = id
        v.display(node.entry, spec: icons[node.entry.path], selected: node.entry.path == current)
        return v
    }
    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? TreeNode else { return }
        expand.insert(node.entry.path)
        if node.children == nil { request(node) }
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? TreeNode { expand.remove(node.entry.path) }
    }
    func beginSearch(_ query: String? = nil) {
        window?.makeFirstResponder(search)
        if let query {
            search.stringValue = query
            search.currentEditor()?.selectedRange = NSRange(location: query.units, length: 0)
            refreshSearch()
            needsLayout = true
        } else {
            search.selectText(nil)
        }
    }
    func endSearch(restoreFocus: Bool) {
        results.discard()
        search.stringValue = ""
        needsLayout = true
        if restoreFocus { onSearchEnd?() }
    }
    private func refreshSearch() {
        let q = search.stringValue.trimmed
        if !q.isEmpty, let vault { results.search(q, vault: vault, names: false) } else { results.discard() }
    }
    func controlTextDidChange(_ obj: Notification) {
        refreshSearch()
        needsLayout = true
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): endSearch(restoreFocus: true)
        case #selector(NSResponder.moveDown(_:)): results.select(1)
        case #selector(NSResponder.moveUp(_:)): results.select(-1)
        case #selector(NSResponder.insertNewline(_:)): if !search.stringValue.isEmpty { results.openSelected() }
        default: return false
        }
        return true
    }
}
