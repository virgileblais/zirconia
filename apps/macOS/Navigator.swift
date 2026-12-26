import AppKit
import ZirconiaCore
import ZirconiaShared
import ZirconiaStorage

private final class TreeNode: NSObject {
    let entry: Entry
    var children: [TreeNode]?
    var lookup = [String: TreeNode]()
    var loading = false
    var invalidated = false
    var order: FileOrder?
    var time: Int64
    init(_ entry: Entry) {
        self.entry = entry
        time = entry.time ?? 0
    }
}

private final class FileOutline: NSOutlineView {
    var openTab: ((String) -> Void)?
    var rename: ((Entry) -> Void)?
    private weak var rangeAnchor: TreeNode?
    var validatedFolder: String?
    var dragMoved: ((NSPoint) -> Void)?
    var dragFinished: (() -> Void)?

    // AppKit can reuse a validated drop while the pointer moves within one row.
    // Keep measuring the position even when the destination hasn't changed.
    override func wantsPeriodicDraggingUpdates() -> Bool { true }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        dragMoved?(sender.draggingLocation)
        return operation
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        if operation.isEmpty { validatedFolder = nil }
        dragMoved?(sender.draggingLocation)
        return operation
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        dragFinished?()
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        // This destination callback is optional. NSOutlineView has no
        // superclass implementation to call when a drag ends elsewhere.
        dragFinished?()
    }

    // The source-list highlight includes the indentation, icon padding and
    // trailing space outside frameOfCell. Exclude only its actual gutters.
    func nodeHit(at locationInWindow: NSPoint) -> (row: Int, disclosure: Bool)? {
        let point = convert(locationInWindow, from: nil)
        guard !isHiddenOrHasHiddenAncestor, visibleRect.contains(point) else { return nil }
        let row = row(at: point)
        guard row >= 0 else { return nil }
        let highlight = rect(ofRow: row).insetBy(dx: 10, dy: 0)
        guard NSBezierPath(roundedRect: highlight, xRadius: 7, yRadius: 7).contains(point) else { return nil }
        return (row, frameOfOutlineCell(atRow: row).contains(point))
    }
    @discardableResult func clearRange() -> Bool {
        guard numberOfSelectedRows > 1 else { return false }
        rangeAnchor = nil
        deselectAll(nil)
        return true
    }
    override func cancelOperation(_ sender: Any?) {
        if !clearRange() { super.cancelOperation(sender) }
    }
    private func tryOpenTab(_ row: Int) -> Bool {
        guard let entry = (item(atRow: row) as? TreeNode)?.entry, !entry.directory else { return false }
        openTab?(entry.path)
        return true
    }
    override func mouseDown(with event: NSEvent) {
        guard let hit = nodeHit(at: event.locationInWindow) else {
            clearRange()
            return
        }
        let end = hit.row
        if event.modifierFlags.contains(.command) && tryOpenTab(end) { return }
        if event.modifierFlags.contains(.shift), selectedRow >= 0 {
            // Keep the original endpoint as the user extends, shrinks or
            // reverses the range. Never activate a folder on a Shift-click.
            let anchor = rangeAnchor.map { row(forItem: $0) } ?? -1
            let start = anchor >= 0 && isRowSelected(anchor) ? anchor : selectedRow
            rangeAnchor = item(atRow: start) as? TreeNode
            window?.makeFirstResponder(self)
            selectRowIndexes(IndexSet(integersIn: min(start, end)...max(start, end)), byExtendingSelection: false)
            return
        }
        rangeAnchor = nil
        if event.clickCount == 2, !hit.disclosure, !event.modifierFlags.contains(.control),
            let node = item(atRow: end) as? TreeNode,
            let cell = view(atColumn: 0, row: end, makeIfNecessary: true) as? FileRow,
            cell.name.bounds.contains(cell.name.convert(event.locationInWindow, from: nil))
        {
            selectRowIndexes(IndexSet(integer: end), byExtendingSelection: false)
            rename?(node.entry)
            return
        }
        super.mouseDown(with: event)
    }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 {
            guard let row = nodeHit(at: event.locationInWindow)?.row else { return }
            if tryOpenTab(row) { return }
        }
        super.otherMouseDown(with: event)
    }
    var context: (([Entry]) -> NSMenu?)?
    var selectedEntries: [Entry] {
        selectedRowIndexes.compactMap { (item(atRow: $0) as? TreeNode)?.entry }
    }
    var onCopy: (([Entry], Bool) -> Void)?
    var onPaste: (() -> Void)?
    var canPaste: (() -> Bool)?
    @objc func copy(_ sender: Any?) { onCopy?(selectedEntries, false) }
    @objc func cut(_ sender: Any?) { onCopy?(selectedEntries, true) }
    @objc func paste(_ sender: Any?) { onPaste?() }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): return numberOfSelectedRows > 0
        case #selector(paste(_:)): return canPaste?() == true
        default: return super.validateUserInterfaceItem(item)
        }
    }
    var onKey: ((UInt16) -> Bool)?
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = nodeHit(at: event.locationInWindow)?.row, let node = item(atRow: i) as? TreeNode else {
            return context?([])
        }
        return context?(isRowSelected(i) ? selectedEntries : [node.entry])
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && clearRange() { return }
        if onKey?(event.keyCode) != true { super.keyDown(with: event) }
    }
}

final class Navigator: Panel, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    let newNote = ActionButton("square.and.pencil", tip: "New note (⌘N)", size: 13, color: .mutedInk)
    let search = NSSearchField()
    private let favoritesTitle = label("Favorites", 12, .semibold, .mutedInk)
    private let favoritesView = Panel()
    private let filesTitle = label("Files", 12, .semibold, .mutedInk)
    let sort = ActionButton("arrow.up.arrow.down", tip: "Sort files", size: 12, color: .mutedInk)
    private(set) var order = FileOrder()
    var onSort: ((FileOrder) -> Void)?
    let newFolder = ActionButton("folder.badge.plus", tip: "New folder (⌘⇧N)", size: 13, color: .mutedInk)
    private let collapse = ActionButton(
        "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left", tip: "Collapse all folders", size: 12,
        color: .mutedInk)
    private let tree = FileOutline()
    private let scroll = NSScrollView()
    let results = Results()
    private let empty = label("", 12, .regular, .secondaryLabelColor)
    private let queue = DispatchQueue(label: "Zirconia.folders", qos: .userInitiated)
    private var root = TreeNode(Entry(path: "", directory: true))
    private var vault: Vault?
    private var current = ""
    private var expand = Set<String>()
    private var collapsedPaths = Set<String>() {
        didSet {
            guard oldValue.isEmpty != collapsedPaths.isEmpty else { return }
            let restore = !collapsedPaths.isEmpty
            let title = restore ? "Restore expanded folders" : "Collapse all folders"
            collapse.toolTip = title
            collapse.setAccessibilityLabel(title)
            collapse.image = symbol(
                restore
                    ? "arrow.up.left.and.arrow.down.right"
                    : "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left", 12)
        }
    }
    // Revealing a search hit may require several lazy folder loads. Keep it
    // separate from the open document, which stays bold and editable.
    private var pendingReveal: String?
    private var renameTarget: Entry?
    private var renameRequests = Set<String>()
    private(set) var nameField: NSTextField?
    private var deferredReloads = Set<String>()
    private var cancelled = false
    var isRenaming: Bool { renameTarget != nil }
    var renamingPath: String? { renameTarget?.path }
    var onRename: ((Entry, String) -> Void)?
    var onTrash: (([Entry]) -> Void)?
    var onMove: (([FileMove]) -> Bool)?
    var onCopy: (([Entry], Bool) -> Void)?
    var onPaste: ((String) -> Void)?
    var canPaste: (() -> Bool)?
    private let dragType = NSPasteboard.PasteboardType("com.virgileblais.Zirconia.tree-node")
    private var trackingDrop = false
    private var hover: (node: TreeNode, point: NSPoint, start: TimeInterval, blink: TimeInterval?)?
    private weak var blinkingRow: NSView?
    private weak var openingFolder: TreeNode?
    var openItem: ((String) -> Void)?
    var openTab: ((String) -> Void)?
    var context: (([Entry]) -> NSMenu?)?
    var onSearchEnd: (() -> Void)?
    var icons = [String: FileIcon]() {
        didSet {
            let visible = tree.rows(in: tree.visibleRect)
            if visible.location != NSNotFound {
                for row in visible.location..<visible.end {
                    guard let item = (tree.item(atRow: row) as? TreeNode)?.entry,
                        oldValue[item.path] != icons[item.path],
                        let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileRow
                    else { continue }
                    cell.icon.apply(icons[item.path] ?? .fallback(item))
                }
            }
            if !results.isHidden { results.refreshIcons() }
            setupFavorites()
        }
    }
    var favorites = [String]() { didSet { setupFavorites() } }
    var treeFocused: Bool { window?.firstResponder === tree && !scroll.isHidden && !isRenaming }
    var selectedEntries: [Entry] { tree.selectedEntries }

    // Called before dispatch so blank areas that never take keyboard focus
    // also end a range. Leave presses on selected rows to AppKit until it
    // distinguishes a single click from a group drag or a context menu.
    func prepareForClick(_ event: NSEvent) {
        guard tree.numberOfSelectedRows > 1 else { return }
        if let hit = tree.nodeHit(at: event.locationInWindow) {
            if event.type == .leftMouseDown && event.modifierFlags.contains(.shift) { return }
            if tree.isRowSelected(hit.row) {
                if event.type == .rightMouseDown { return }
                if event.type == .leftMouseDown && !event.modifierFlags.contains(.command) && !hit.disclosure {
                    return
                }
            }
        }
        tree.clearRange()
    }
    var selectedFolder: String {
        if tree.numberOfSelectedRows == 1, let item = (tree.item(atRow: tree.selectedRow) as? TreeNode)?.entry {
            return item.directory ? item.path : item.path.parentPath
        }
        return current.parentPath
    }
    var expandedPaths: [String] { Array(expand) }
    private var selectedHit: String?
    var searchTerm: String {
        if let selectedHit { return selectedHit }
        let term = results.request.query ?? ""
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
    func row(for path: String) -> Int? {
        guard let node = find(path) else { return nil }
        let row = tree.row(forItem: node)
        return row < 0 ? nil : row
    }
    func anchor(for path: String) -> NSRect? {
        guard !scroll.isHidden, let row = row(for: path) else { return nil }
        let rect = tree.frameOfCell(atColumn: 0, row: row)
        guard tree.visibleRect.intersects(rect) else { return nil }
        return convert(rect, from: tree)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        collapse.run = { [weak self] in self?.toggleFolders() }
        sort.run = { [weak self] in
            if let self { self.sortMenu().show(below: self.sort) }
        }
        search.placeholderString = "Search"
        search.delegate = self
        search.controlSize = .large
        search.sendsSearchStringImmediately = true
        search.sendsWholeSearchString = false
        search.setAccessibilityLabel("Search")
        search.toolTip = "Search with AND, OR, NOT, “exact phrases”, #tags, before:MM-DD-YYYY or after:MM-DD-YYYY"
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 80
        tree.addTableColumn(column)
        tree.outlineTableColumn = column
        tree.style = .sourceList
        tree.allowsMultipleSelection = true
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
        tree.registerForDraggedTypes([dragType])
        tree.setDraggingSourceOperationMask(.move, forLocal: true)
        tree.setDraggingSourceOperationMask(.copy, forLocal: false)
        tree.target = self
        tree.action = #selector(pick)
        tree.context = { [weak self] in self?.context?($0) }
        tree.openTab = { [weak self] in self?.openTab?($0) }
        tree.rename = { [weak self] in self?.beginRename($0) }
        tree.dragMoved = { [weak self] point in
            guard let self else { return }
            self.trackDrop(self.tree.validatedFolder, at: point)
        }
        tree.dragFinished = { [weak self] in self?.finishDrag() }
        tree.onCopy = { [weak self] in self?.onCopy?($0, $1) }
        tree.canPaste = { [weak self] in self?.canPaste?() == true }
        tree.onPaste = { [weak self] in
            guard let self else { return }
            self.onPaste?(self.tree.selectedRow < 0 ? "" : self.selectedFolder)
        }
        tree.setAccessibilityLabel("Files")
        tree.onKey = { [weak self] code in
            guard let self else { return false }
            if code == 51 || code == 117, !self.isRenaming, self.tree.numberOfSelectedRows > 0 {
                self.onTrash?(self.selectedEntries)
                return true
            }
            if code == 120, self.tree.numberOfSelectedRows == 1,
                let item = self.tree.item(atRow: self.tree.selectedRow) as? TreeNode
            {
                self.beginRename(item.entry)
                return true
            }
            guard code == 36 || code == 76 else { return false }
            self.pick()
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
        results.activated = { [weak self] entry in
            guard let self else { return }
            if entry.directory { return self.reveal(entry.path) }
            self.selectedHit = entry.target.isEmpty ? nil : entry.target
            self.openItem?(entry.path)
            self.selectedHit = nil
        }
        add(
            search, favoritesTitle,
            favoritesView, filesTitle,
            sort, collapse, newNote, newFolder, scroll, empty, results)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        search.place(12, 10, w - 24, search.intrinsicContentSize.height)
        let active = results.request.query != nil
        let pinned = !favorites.isEmpty && !active
        favoritesTitle.isHidden = !pinned
        favoritesView.isHidden = !pinned
        favoritesTitle.place(21, 60, w - 35, 18)
        let pinnedHeight = CGFloat(min(favorites.count, 5) * 30)
        favoritesView.place(11, 84, w - 22, pinnedHeight)
        for (i, row) in favoritesView.subviews.enumerated() { row.place(0, CGFloat(i) * 30, w - 22, 29) }
        let top: CGFloat = pinned ? 101 + pinnedHeight : 59
        filesTitle.stringValue = active ? "Search results" : "Files"
        filesTitle.place(21, top, w - (active ? 42 : 151), 18)
        sort.place(w - 126, top - 5, 26, 26)
        newNote.place(w - 97, top - 5, 26, 26)
        newNote.isHidden = active
        sort.isHidden = active
        newFolder.place(w - 68, top - 5, 26, 26)
        collapse.place(w - 39, top - 5, 26, 26)
        collapse.isHidden = active
        newFolder.isHidden = active
        let y = top + 25
        scroll.place(0, y, w, h - y - 8)
        tree.sizeLastColumnToFit()
        scroll.isHidden = active
        empty.place(12, y + 18, w - 24, 20)
        empty.isHidden = active || empty.stringValue.isEmpty
        results.isHidden = !active
        results.frame = scroll.frame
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
            row.menu = context?([file])
            favoritesView.addSubview(row)
            row.place(0, CGFloat(i) * 30, favoritesView.bounds.width, 29)
        }
        needsLayout = true
    }

    func sortMenu() -> NSMenu {
        let menu = NSMenu()
        for key in FileOrder.Key.allCases {
            menu.entry(key.title, checked: key == order.key) { [weak self] in
                self?.setOrder(FileOrder(key: key, descending: key.isDate))
            }
        }
        menu.separator()
        for descending in [false, true] {
            let name =
                order.key.isDate ? (descending ? "Newest First" : "Oldest First") : (descending ? "Z to A" : "A to Z")
            menu.entry(name, checked: order.descending == descending) { [weak self] in
                if let self { self.setOrder(FileOrder(key: self.order.key, descending: descending)) }
            }
        }
        return menu
    }
    func setOrder(_ next: FileOrder) {
        guard order != next else { return }
        order = next
        onSort?(next)
        refreshRoot()
    }
    func use(_ vault: Vault, expanded: [String], order: FileOrder) {
        finishDrag()
        cancelRename()
        self.order = order
        self.vault = vault
        results.request.discard()
        current = ""
        pendingReveal = nil
        collapsedPaths.removeAll()
        expand = Set(expanded)
        search.stringValue = ""
        root = TreeNode(Entry(path: "", directory: true))
        tree.reloadData()
        refreshRoot()
        needsLayout = true
    }
    func expandFolders(_ paths: [String]) {
        if !paths.isEmpty { collapsedPaths.removeAll() }
        expand.formUnion(paths)
        for path in paths.sorted() {
            if let node = find(path) { tree.expandItem(node) }
        }
    }
    func updateExpandedPaths(_ transform: (String) -> String?) {
        expand = Set(expand.compactMap(transform))
        collapsedPaths = Set(collapsedPaths.compactMap(transform))
    }

    func refreshSearch() { results.request.refresh() }

    func refreshRoot() {
        if root.children == nil { empty.stringValue = "Loading…" }
        request(root)
    }
    func refreshFolders(for paths: [String]) {
        // A regular save changes the search index, not the directory listing.
        // Don't enumerate a 100k-file folder or rebuild the outline on every edit.
        guard let vault else { return }
        let loadedRoot = root
        let sort = order
        queue.async { [weak self, weak loadedRoot] in
            let existence = paths.map { path -> (String, Bool, Int64) in
                var info = stat()
                let exists = lstat(vault.url(path).path, &info) == 0
                let date = sort.key == .created ? info.st_birthtimespec : info.st_mtimespec
                return (path, exists, Int64(date.tv_sec) &* 1_000_000_000 &+ Int64(date.tv_nsec))
            }
            DispatchQueue.main.async {
                guard let self, self.root === loadedRoot else { return }
                var parents = Set<String>()
                for (path, exists, date) in existence {
                    let parent = path.parentPath
                    guard !parents.contains(parent), let node = self.find(parent), node.children != nil else {
                        continue
                    }
                    if (node.lookup[path] != nil) != exists {
                        parents.insert(parent)
                    } else if sort.key.isDate, self.order == sort, let child = node.lookup[path], child.time != date {
                        if self.isRenaming || paths.count > 64 || node.loading {
                            parents.insert(parent)
                        } else {
                            self.updateTime(date, of: child, in: node)
                        }
                    }
                }
                for path in parents {
                    if let node = self.find(path) { self.request(node) }
                }
            }
        }
    }
    // Move one row on a date change. No directory walk, no read of sibling
    // timestamps, and no rebuild of the outline while the user is typing.
    private func updateTime(_ time: Int64, of item: TreeNode, in parent: TreeNode) {
        guard parent.order == order, let children = parent.children else { return }
        func before(_ a: TreeNode, _ b: TreeNode) -> Bool {
            if a === b { return false }
            if a.entry.directory != b.entry.directory { return a.entry.directory }
            let less =
                a.time == b.time ? a.entry.path.utf8.lexicographicallyPrecedes(b.entry.path.utf8) : a.time < b.time
            return order.descending ? !less : less
        }
        func insertionPoint(skipping old: Int? = nil) -> Int {
            var left = 0
            var right = children.count - (old == nil ? 0 : 1)
            while left < right {
                let middle = (left + right) / 2
                let index = middle >= (old ?? children.count) ? middle + 1 : middle
                if before(children[index], item) { left = middle + 1 } else { right = middle }
            }
            return left
        }
        let old = insertionPoint()
        guard old < children.count, children[old] === item else {
            request(parent)
            return
        }
        item.time = time
        let position = insertionPoint(skipping: old)
        guard position != old else { return }
        parent.children?.remove(at: old)
        parent.children?.insert(item, at: position)
        if parent === root || tree.isItemExpanded(parent) {
            let outlineParent = parent === root ? nil : parent
            tree.moveItem(at: old, inParent: outlineParent, to: position, inParent: outlineParent)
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
        if nameField != nil {
            deferredReloads.insert(node.entry.path)
            return
        }
        if node.loading {
            node.invalidated = true
            return
        }
        node.loading = true
        let path = node.entry.path
        let sort = order
        let old = node.order == order ? node.lookup : [:]
        queue.async { [weak self, weak node] in
            let loaded = Result { () throws -> ([TreeNode], [String: TreeNode], [TreeNode]) in
                let entries = try vault.entries(in: path, order: sort)
                var index = [String: TreeNode](minimumCapacity: entries.count)
                var folders = [TreeNode]()
                let items = entries.map { entry in
                    let found = old[entry.path]
                    let child =
                        (found?.entry.directory == entry.directory && found?.entry.time == entry.time ? found : nil)
                        ?? TreeNode(entry)
                    index[entry.path] = child
                    if entry.directory { folders.append(child) }
                    return child
                }
                return (items, index, folders)
            }
            DispatchQueue.main.async {
                guard let self, let node, self.vault === vault else { return }
                node.loading = false
                if self.order != sort {
                    node.invalidated = false
                    self.request(node)
                    return
                }
                if self.nameField != nil {
                    self.deferredReloads.insert(path)
                    return
                }
                switch loaded {
                case .success((let items, let index, let folders)):
                    let timing = PerformanceTrace()
                    // A watcher refresh must not replace a range with the open
                    // document, or select a new file that inherited a row number.
                    let preserve = self.pendingReveal == nil && (self.treeFocused || self.tree.numberOfSelectedRows > 1)
                    let selected = preserve ? self.selectedEntries.map(\.path) : []
                    node.order = sort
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
                    if self.isRenaming {
                        self.revealNameField()
                    } else if preserve {
                        let rows = IndexSet(selected.compactMap { self.row(for: $0) })
                        self.tree.selectRowIndexes(rows, byExtendingSelection: false)
                    } else if self.pendingReveal != nil || !self.current.isEmpty {
                        self.selectCurrent(scroll: self.pendingReveal != nil)
                    }
                    timing.mark("Reveal current file")
                case .failure(let e):
                    self.empty.stringValue = e.localizedDescription
                    if self.renameTarget?.path.parentPath == path { self.cancelRename() }
                }
                self.needsLayout = true
                if node.invalidated {
                    node.invalidated = false
                    self.request(node)
                }
            }
        }
    }

    func select(_ path: String, reveal: Bool = true, deferExpansion: Bool = false) {
        if reveal && isRenaming && path != renameTarget?.path {
            if nameField != nil { window?.makeFirstResponder(tree) }
            renameTarget = nil
        }
        let old = current
        current = path
        if path.isEmpty { tree.deselectAll(nil) }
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
        pendingReveal = reveal && !path.isEmpty ? path : nil
        if reveal { endSearch(restoreFocus: false) }
        if !reveal && tree.numberOfSelectedRows > 1 { return }
        selectCurrent(scroll: reveal, allowExpansion: !deferExpansion)
    }
    func reveal(_ path: String) {
        endSearch(restoreFocus: false)
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(tree)
        pendingReveal = path
        selectCurrent(scroll: true)
    }
    func revealPendingSelection() {
        if pendingReveal != nil { selectCurrent(scroll: true) }
    }
    var currentRowSelected: Bool {
        tree.selectedRow >= 0 && (tree.item(atRow: tree.selectedRow) as? TreeNode)?.entry.path == current
    }
    private func selectCurrent(scroll: Bool, allowExpansion: Bool = true) {
        guard !isRenaming else { return }
        let target = pendingReveal ?? current
        var node = root
        var component = ""
        for name in target.split(separator: "/") {
            component = component.isEmpty ? String(name) : component + "/" + name
            guard let next = node.lookup[component] else { return }
            if next.entry.directory && (component != target || target == current) && !tree.isItemExpanded(next) {
                if !scroll || !allowExpansion { return }
                tree.expandItem(next)
            }
            node = next
        }
        guard node !== root else { return }
        let row = tree.row(forItem: node)
        if row >= 0 {
            if tree.numberOfSelectedRows != 1 || tree.selectedRow != row {
                tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            if scroll && !tree.visibleRect.contains(tree.rect(ofRow: row)) { tree.scrollRowToVisible(row) }
            pendingReveal = nil
        }
    }

    // Request only the missing ancestors. A just-created item may still be
    // absent from the listing, or inside a folder that has never been opened.
    func beginRename(_ item: Entry) {
        guard !item.path.isEmpty else { return }
        if nameField != nil { window?.makeFirstResponder(tree) }
        endSearch(restoreFocus: false)
        layoutSubtreeIfNeeded()
        renameTarget = item
        renameRequests.removeAll()
        revealNameField()
    }

    private func revealNameField() {
        guard let item = renameTarget, nameField == nil else { return }
        var parent = root
        var path = ""
        for part in item.path.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            guard let node = parent.lookup[path] else {
                if let vault, FileManager.default.fileExists(atPath: vault.url(item.path).path) {
                    if parent.loading { return }
                    // The index intentionally omits hidden and dependency folders.
                    // Never keep listing the same parent for an invisible item.
                    if renameRequests.insert(parent.entry.path).inserted {
                        request(parent)
                    } else {
                        renameTarget = nil
                    }
                } else {
                    renameTarget = nil
                }
                return
            }
            if node.entry.directory && path != item.path { tree.expandItem(node) }
            parent = node
        }
        let row = tree.row(forItem: parent)
        guard row >= 0 else {
            renameTarget = nil
            return
        }
        tree.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tree.scrollRowToVisible(row)
        tree.layoutSubtreeIfNeeded()
        guard let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileRow else {
            renameTarget = nil
            return
        }
        cell.layoutSubtreeIfNeeded()
        let field = NSTextField(string: item.name)
        field.setAccessibilityLabel(item.directory ? "Folder name" : "File name")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        field.autoresizingMask = [.width]
        cell.name.isHidden = true
        cell.addSubview(field)
        let x = cell.name.frame.minX - 3
        field.place(x, 3, cell.bounds.width - x - 2, 24)
        nameField = field
        cancelled = false
        field.selectText(nil)
        let stem = item.directory ? item.name : item.name.ns.deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: stem.units)
    }

    func cancelRename() {
        cancelled = true
        if nameField != nil { window?.makeFirstResponder(tree) }
        renameTarget = nil
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = nameField, notification.object as? NSTextField === field, let item = renameTarget else {
            return
        }
        nameField = nil
        renameTarget = nil
        (field.superview as? FileRow)?.name.isHidden = false
        field.removeFromSuperview()
        let pending = deferredReloads
        deferredReloads.removeAll()
        if !cancelled && field.stringValue != item.name { onRename?(item, field.stringValue) }
        for path in pending {
            if let node = find(path) { request(node) }
        }
    }

    // Offer one standard file URL per row to other apps. Only this outline
    // can use the private identifier to perform a move inside the vault.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard !isRenaming, let vault, let node = item as? TreeNode, node !== root,
            let source = FileTarget(node.entry, in: vault)
        else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(source.url.absoluteString, forType: .fileURL)
        pasteboardItem.setString(node.entry.path, forType: dragType)
        return pasteboardItem
    }
    private func dragSources(_ info: NSDraggingInfo) -> [String]? {
        guard info.draggingSource as? NSOutlineView === tree else { return nil }
        return dragSources(from: info.draggingPasteboard)
    }
    func dragSources(from board: NSPasteboard) -> [String]? {
        guard let items = board.pasteboardItems else { return nil }
        let paths = items.compactMap { $0.string(forType: dragType) }
        return paths.count == items.count ? paths : nil
    }
    private func dropFolder(_ proposed: Any?) -> TreeNode? {
        guard let node = proposed as? TreeNode else { return root }
        return node.entry.directory ? node : find(node.entry.path.parentPath)
    }
    func dropMoves(_ sources: [String], in folder: String) -> [FileMove]? {
        let entries = sources.compactMap { find($0)?.entry }
        guard entries.count == sources.count, let target = find(folder), target.entry.directory,
            let moves = FileSelection(entries).moves(into: folder),
            moves.allSatisfy({ target.lookup[$0.destination] == nil })
        else { return nil }
        return moves
    }
    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        trackingDrop = true
        tree.validatedFolder = nil
        guard let sources = dragSources(info), let folder = dropFolder(item),
            dropMoves(sources, in: folder.entry.path) != nil
        else { return [] }
        tree.validatedFolder = folder.entry.path
        outlineView.setDropItem(folder === root ? nil : folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        !trackingDrop || (item as? TreeNode) === openingFolder
    }

    private func cancelHover() {
        blinkingRow?.layer?.removeAnimation(forKey: "folderHover")
        blinkingRow = nil
        hover = nil
    }

    func finishDrag() {
        trackingDrop = false
        tree.validatedFolder = nil
        cancelHover()
    }

    func trackDrop(_ folder: String?, at point: NSPoint, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        trackingDrop = true
        guard let folder, let hit = tree.nodeHit(at: point),
            let node = tree.item(atRow: hit.row) as? TreeNode, node.entry.directory,
            node.entry.path == folder, !tree.isItemExpanded(node)
        else {
            cancelHover()
            return
        }
        // Compare to the starting point, not the previous event. Slow movement
        // across a folder should not accumulate time toward opening it.
        guard let rest = hover, rest.node === node, hypot(rest.point.x - point.x, rest.point.y - point.y) <= 4 else {
            cancelHover()
            hover = (node, point, now, nil)
            return
        }
        guard now - rest.start >= 0.65 else { return }
        if let blink = rest.blink {
            guard now - blink >= 0.32 else { return }
            cancelHover()
            openingFolder = node
            tree.expandItem(node)
            openingFolder = nil
        } else {
            hover?.blink = now
            let row = tree.view(atColumn: 0, row: hit.row, makeIfNecessary: false)
            blinkingRow = row
            row?.wantsLayer = true
            let flash = CAKeyframeAnimation(keyPath: "opacity")
            flash.values = [1, 0.2, 1, 0.2, 1]
            flash.duration = 0.32
            row?.layer?.add(flash, forKey: "folderHover")
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int)
        -> Bool
    {
        finishDrag()
        guard let sources = dragSources(info), let folder = dropFolder(item) else { return false }
        return drop(sources, in: folder.entry.path)
    }
    func drop(_ sources: [String], in folder: String) -> Bool {
        guard let moves = dropMoves(sources, in: folder) else { return false }
        return onMove?(moves) == true
    }

    func toggleFolders() {
        if !collapsedPaths.isEmpty {
            expandFolders(Array(collapsedPaths))
            selectCurrent(scroll: false)
            return
        }
        guard !expand.isEmpty else { return }
        pendingReveal = nil
        collapsedPaths = expand
        expand.removeAll()
        tree.collapseItem(nil, collapseChildren: true)
    }
    @objc private func pick() {
        guard tree.numberOfSelectedRows == 1, let node = tree.item(atRow: tree.selectedRow) as? TreeNode else {
            return
        }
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
        collapsedPaths.removeAll()
        expand.insert(node.entry.path)
        if node.children == nil { request(node) }
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? TreeNode { expand.remove(node.entry.path) }
    }
    func beginSearch(_ query: String? = nil) {
        tree.clearRange()
        window?.makeFirstResponder(search)
        if let query {
            search.stringValue = query
            search.currentEditor()?.selectedRange = NSRange(location: query.units, length: 0)
            updateSearch(query)
        } else {
            search.selectText(nil)
            updateSearch(search.liveValue)
        }
    }
    func endSearch(restoreFocus: Bool) {
        search.stringValue = ""
        updateSearch("")
        if restoreFocus { onSearchEnd?() }
    }
    private func updateSearch(_ text: String) {
        let query = text.trimmed
        if !query.isEmpty, let vault {
            results.request.search(query, vault: vault, scope: .sidebar)
        } else {
            results.request.discard()
        }
        needsLayout = true
    }
    func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSSearchField === search { preparePatternInput(search) }
    }
    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender === search { updateSearch(sender.liveValue) }
    }
    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === search else { return }
        updateSearch(search.liveValue)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if control === nameField {
            let cancel = command == #selector(NSResponder.cancelOperation(_:))
            guard cancel || command == #selector(NSResponder.insertNewline(_:)) else { return false }
            let returnToNote = renameTarget?.path == current
            cancelled = cancel
            window?.makeFirstResponder(tree)
            if returnToNote { onSearchEnd?() }
            return true
        }
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): endSearch(restoreFocus: true)
        case #selector(NSResponder.moveDown(_:)): results.select(1)
        case #selector(NSResponder.moveUp(_:)): results.select(-1)
        case #selector(NSResponder.insertNewline(_:)):
            updateSearch(textView.string)
            results.openSelected()
        default: return false
        }
        return true
    }
}
