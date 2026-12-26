import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

final class Workspace: NSObject, NSWindowDelegate {
    let window: NSWindow
    let view: WorkspaceView
    unowned let manager: WorkspaceManager
    var prefs: UserDefaults { manager.prefs }
    var scratch: URL? { manager.scratch }
    var testing: Bool { scratch != nil }
    private var prefersRaw: Bool
    let quick = QuickOpen()
    var iconPopover: NSPopover?
    var editor: SourceEditor { view.editor }
    var nav: Navigator { view.sidebar }
    private(set) var session: VaultSession?
    var vault: Vault? { session?.vault }
    private(set) var current = ""
    private(set) var file: OpenFile?
    private(set) var preview: FilePreview?
    private(set) var loaded = false
    private(set) var edited = false
    private var autoSave: DispatchWorkItem?
    private var headingOnDisk: String?
    private var headingChanged = false
    private var headingWork: DispatchWorkItem?
    private var readGeneration = 0
    private var pendingRead: DispatchWorkItem?
    private var saveBlocked = false
    private typealias Visit = NavigationHistory.Visit
    // A second history command can arrive before the first read completes.
    private var pendingSelection: NSRange?
    private var visit: Visit {
        Visit(path: current, selection: file == nil ? pendingSelection : editor.sourceSelection)
    }
    private var history = NavigationHistory()
    var creations = CreationHistory()
    private var savedOffsets = [String: Int]()
    let attachments = DispatchQueue(label: "Zirconia.attachments", qos: .userInitiated)
    var pendingFileOperations = 0
    var afterFileOperations: (() -> Void)?
    private let loading = DispatchQueue(label: "Zirconia.open", qos: .userInitiated)
    var didLoad: (() -> Void)?
    var key: String { "vault." + (vault?.id ?? "") + "." }

    init(manager: WorkspaceManager, beside source: Workspace?) {
        self.manager = manager
        prefersRaw = source?.prefersRaw ?? manager.prefs.bool(forKey: "raw")
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1400, height: 920)
        let size =
            manager.scratch != nil
            ? NSSize(width: 1300, height: 848)
            : NSSize(width: min(1330, screen.width - 60), height: min(870, screen.height - 50))
        window = WorkspaceWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        view = WorkspaceView(frame: NSRect(origin: .zero, size: size))
        super.init()
        window.title = "Zirconia"
        window.titleVisibility = .hidden
        window.tabbingIdentifier = "Zirconia"
        window.tab.title = "New Tab"
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = .page
        window.contentMinSize = NSSize(width: 760, height: 540)
        let split = WorkspaceSplit(view)
        window.contentViewController = split
        view.split = split
        window.toolbar = view.header.bar
        window.setContentSize(size)
        window.delegate = self
        if testing {
            window.setFrameOrigin(NSPoint(x: -6000, y: 50))
        } else if let source {
            let frame = source.window.frame
            if !source.window.styleMask.contains(.fullScreen) { window.setFrame(frame, display: false) }
            let next = window.cascadeTopLeft(from: NSPoint(x: frame.minX, y: frame.maxY))
            window.cascadeTopLeft(from: next)
        } else {
            window.center()
            window.setFrameAutosaveName("ZirconiaWindow")
        }
        if let source {
            view.sidebarVisible = source.view.sidebarVisible
            editor.fullWidth = source.editor.fullWidth
            view.formatVisible = source.view.formatVisible
            view.sidebarWidth = source.view.sidebarWidth
            editor.fontSize = source.editor.fontSize
        } else {
            view.sidebarVisible = !prefs.bool(forKey: "hideSidebar")
            editor.fullWidth = prefs.bool(forKey: "fullWidth")
            view.formatVisible = !prefs.bool(forKey: "hideToolbar")
            if prefs.double(forKey: "sidebarWidth") > 0 {
                view.sidebarWidth = CGFloat(prefs.double(forKey: "sidebarWidth"))
            }
            if prefs.double(forKey: "fontSize") > 0 { editor.fontSize = CGFloat(prefs.double(forKey: "fontSize")) }
        }
        connect()
    }

    func showWindow() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if testing { window.orderFront(nil) } else { window.makeKeyAndOrderFront(nil) }
        view.layoutSubtreeIfNeeded()
    }
    func start(at path: URL? = nil) {
        showWindow()
        if let path {
            openURL(path)
            return
        }
        if let previous = prefs.string(forKey: "lastFolder"), FileManager.default.fileExists(atPath: previous) {
            if use(URL(fileURLWithPath: previous)) { return }
        }
        view.showWelcome(folder: { [weak self] in self?.chooseFolder() }, file: { [weak self] in self?.chooseFile() })
    }
    func openURL(_ url: URL) {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else {
            show(AppError("This file or folder could not be found."))
            return
        }
        if directory.boolValue {
            _ = use(url)
            return
        }
        if let relative = vault?.relative(url) {
            open(relative)
        } else {
            _ = use(url.deletingLastPathComponent(), path: url.lastPathComponent)
        }
    }
    func show(_ error: Error) {
        if testing { fputs("Workspace error: \(error.localizedDescription)\n", stderr) } else { presentError(error) }
    }

    private func connect() {
        nav.openItem = { [weak self] path in
            guard let self else { return }
            let term = self.nav.searchTerm
            self.open(path, search: term.isEmpty ? nil : term)
        }
        nav.context = { [weak self] items in self?.fileMenu(items) }
        nav.results.context = { [weak self] item in self?.searchMenu(item) }
        quick.resultMenu = nav.results.context
        quick.revealFolder = { [weak self] path in self?.revealInTree(path) }
        nav.openTab = { [weak self] path in
            if let self { self.manager.newTab(from: self, path: path) }
        }
        nav.onRename = { [weak self] item, name in self?.rename(item, to: name) }
        nav.onTrash = { [weak self] items in self?.trash(items) }
        nav.onMove = { [weak self] moves in self?.relocate(moves) ?? false }
        nav.onCopy = { [weak self] items, cut in self?.copyFiles(items, cut: cut) }
        nav.canPaste = { [weak self] in self?.canPasteFiles == true }
        nav.onPaste = { [weak self] folder in self?.pasteFiles(in: folder) }
        nav.onSort = { [weak self] order in
            guard let self else { return }
            self.prefs.set(try? JSONEncoder().encode(order), forKey: self.key + "fileOrder")
        }
        nav.onSearchEnd = { [weak self] in if let self { self.window.makeFirstResponder(self.editor.text) } }
        nav.newNote.run = { [weak self] in self?.create() }
        nav.newFolder.run = { [weak self] in self?.create(folder: true) }
        updateHistoryButtons()
        view.back.run = { [weak self] in self?.navigate(back: true) }
        view.forward.run = { [weak self] in self?.navigate(back: false) }
        view.header.sidebar.run = { [weak self] in self?.toggleSidebar() }
        view.header.onFolder = { [weak self] path in
            guard let self else { return }
            if !self.view.sidebarVisible { self.toggleSidebar() }
            self.nav.select(path)
        }
        view.mode.onChange = { [weak self] live in self?.setLive(live) }
        let toolbarKey = "formattingToolbarItems"
        let layoutVersion = "formattingToolbarLayoutVersion"
        view.toolbar.restore(prefs.stringArray(forKey: toolbarKey), version: prefs.integer(forKey: layoutVersion))
        view.toolbar.onCustomize = { [weak manager] items in
            guard let manager else { return }
            manager.prefs.set(items, forKey: toolbarKey)
            manager.prefs.set(FormattingTool.layoutVersion, forKey: layoutVersion)
            for workspace in manager.workspaces { workspace.view.toolbar.restore(items) }
        }
        view.toolbar.onLink = { [weak self] in self?.insertLink() }
        view.toolbar.widthButton.run = { [weak self] in self?.toggleWidth() }
        view.toolbar.displayWidth(editor.fullWidth)
        view.toolbar.onEmbed = { [weak self] in self?.insertLink(embed: true) }
        view.toolbar.onWebsite = { [weak self] in self?.website() }
        view.toolbar.onImport = { [weak self] in self?.importFiles() }
        editor.onSearch = { [weak self] in self?.searchVault($0) }
        editor.onChanged = { [weak self] text in self?.didEdit(text) }
        editor.onModeChanged = { [weak self] live in self?.view.mode.selectedSegment = live ? 0 : 1 }
        editor.onOpen = { [weak self] in self?.follow($0) }
        editor.onAttachments = { [weak self] items in self?.attach(items) }
        editor.suggestions.repository = { [weak self] in self?.vault }
        editor.suggestions.icon = { [weak self] path in self?.nav.icons[path] }
        editor.onNotice = { [weak self] in self?.view.notice($0) }
        editor.makeBlock = { [weak self] block, raw in
            guard let self, let vault = self.vault else { return nil }
            switch block.kind {
            case "table":
                do {
                    let table = try TableWidget(raw: raw)
                    table.onNotice = self.editor.onNotice
                    return table
                } catch { return InvalidTable(error.localizedDescription) }
            case "embed":
                let embed = EmbedWidget(block: block, raw: raw, vault: vault, from: self.current)
                embed.onNotice = self.editor.onNotice
                return embed
            case "callout": return CalloutWidget(block: block, size: self.editor.fontSize)
            case "mermaid": return DiagramWidget(block: block)
            default: return nil
            }
        }
    }

    func toggleWidth() {
        editor.fullWidth.toggle()
        view.toolbar.displayWidth(editor.fullWidth)
        prefs.set(editor.fullWidth, forKey: "fullWidth")
    }
    func toggleEditorMode() {
        setLive(current.supportsSourcePreview ? file != nil : !editor.live)
    }
    func setLive(_ on: Bool) {
        guard commitFieldEdit() else { return }
        if current.supportsSourcePreview && loaded {
            if on != (file == nil) { open(current, record: false, asSource: !on) }
            view.mode.selectedSegment = file == nil ? 0 : 1
            return
        }
        guard file != nil && editor.markdown else { return }
        editor.setLive(on)
        view.mode.selectedSegment = editor.live ? 0 : 1
        if !editor.large {
            prefersRaw = !editor.live
            prefs.set(prefersRaw, forKey: "raw")
        }
    }
    func storeState() {
        guard let vault else { return }
        prefs.set(vault.root.path, forKey: "lastFolder")
        prefs.set(nav.expandedPaths, forKey: key + "expanded")
        if !current.isEmpty && loaded { prefs.set(current, forKey: key + "file") }
        prefs.set(Double(view.sidebarWidth), forKey: "sidebarWidth")
        prefs.set(Double(editor.fontSize), forKey: "fontSize")
        prefs.set(editor.fullWidth, forKey: "fullWidth")
        prefs.set(!view.sidebarVisible, forKey: "hideSidebar")
        prefs.set(!view.formatVisible, forKey: "hideToolbar")
        prefs.set(prefersRaw, forKey: "raw")
    }

    @discardableResult func use(_ root: URL, path: String? = nil, copying source: Workspace? = nil, blank: Bool = false)
        -> Bool
    {
        guard flush() else { return false }
        do {
            let nextSession = try manager.session(for: root)
            let next = nextSession.vault
            iconPopover?.close()
            storeState()
            readGeneration += 1
            pendingRead?.cancel()
            session?.detach(self)
            session = nextSession
            history = NavigationHistory()
            creations = CreationHistory()
            updateHistoryButtons()
            savedOffsets = [:]
            pendingSelection = nil
            current = ""
            file = nil
            preview = nil
            loaded = false
            view.dismissWelcome()
            prefs.set(next.root.path, forKey: "lastFolder")
            let icons = prefs.data(forKey: key + "icons").flatMap {
                try? JSONDecoder().decode([String: FileIcon].self, from: $0)
            }
            nav.icons = icons ?? [:]
            nav.favorites = prefs.stringArray(forKey: key + "favorites") ?? []
            let expanded = prefs.stringArray(forKey: key + "expanded") ?? []
            let order = prefs.data(forKey: key + "fileOrder").flatMap {
                try? JSONDecoder().decode(FileOrder.self, from: $0)
            }
            nav.use(next, expanded: expanded, order: order ?? FileOrder())
            nextSession.attach(self)
            let initial = blank ? "" : path ?? source?.current ?? prefs.string(forKey: key + "file") ?? ""
            if !initial.isEmpty && (path != nil || isLocalFile(next.url(initial))) {
                let selection = source?.current == initial ? source?.visit.selection : nil
                open(initial, asSource: selection != nil, selection: selection)
            } else {
                showEmptyTab(in: next, blank: blank)
                if blank { return true }
                loading.async { [weak self] in
                    let candidates = try? next.entries(in: "")
                    let first = candidates?.first {
                        !$0.directory && FileKind($0.path) == .markdown && isLocalFile(next.url($0.path))
                    }
                    DispatchQueue.main.async {
                        guard let self, self.vault === next, self.current.isEmpty, let first else { return }
                        self.open(first.path)
                    }
                }
            }
            return true
        } catch {
            show(error)
            return false
        }
    }

    private func showEmptyTab(in vault: Vault, blank: Bool) {
        if window.firstResponder === editor.text { window.makeFirstResponder(nil) }
        editor.load("", path: "", live: false)
        let placeholder = EmptyPreview(
            vault.root.lastPathComponent,
            detail: "Choose a file in the sidebar or press ⌘P to find one.", icon: "folder", button: "New Note"
        ) { [weak self] in self?.create() }
        view.show(path: "", view: placeholder, fileKind: .other)
        window.title = vault.root.lastPathComponent + " — Zirconia"
        window.tab.title = blank ? "New Tab" : vault.root.lastPathComponent
        window.tab.toolTip = vault.root.path
    }

    func checkExternalChange() {
        guard let file else { return }
        let observed = file.url
        file.checkExternalChange { [weak self] changed in
            guard let self, self.file === file, file.url == observed, changed else { return }
            guard self.commitFieldEdit() else { return }
            if self.edited || !FileManager.default.fileExists(atPath: file.url.path) {
                self.reviewExternalChange()
            } else {
                self.open(self.current, record: false, force: true, selection: self.editor.sourceSelection)
            }
        }
    }

    func fileURL(_ path: String, notify: Bool) -> URL? {
        guard let vault, !path.isEmpty else { return nil }
        let url = vault.url(path)
        guard vault.relative(url) == path else {
            if notify { view.notice("Choose a file inside this folder.") }
            return nil
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            if notify { view.notice("Couldn’t find \(url.lastPathComponent)") }
            return nil
        }
        return url
    }

    func open(
        _ path: String, fragment: String = "", search: String? = nil, record: Bool = true, force: Bool = false,
        placeCaretAtEnd: Bool = false, asSource: Bool? = nil, selection: NSRange? = nil
    ) {
        guard let vault, let url = fileURL(path, notify: true) else { return }
        if current == path && loaded && !force && file != nil && asSource == nil {
            if !fragment.isEmpty { editor.jump(fragment) }
            if let search { findFirst(search) }
            nav.select(path)
            return
        }
        if !force && !flush() { return }
        if record && current != path { history.record(leaving: visit) }
        let sourceLink: Bool
        switch NoteAnchor(fragment) {
        case .line, .text: sourceLink = true
        default: sourceLink = false
        }
        load(
            path, url: url, in: vault, fragment: fragment, search: search, placeCaretAtEnd: placeCaretAtEnd,
            asSource: asSource ?? (sourceLink || (force && current == path && file != nil)), selection: selection)
    }

    private func load(
        _ path: String, url: URL, in vault: Vault, fragment: String = "", search: String? = nil,
        placeCaretAtEnd: Bool = false, asSource: Bool, selection: NSRange? = nil
    ) {
        let timing = PerformanceTrace()
        let requestSource = path.supportsSourcePreview && asSource
        resetHeading()
        if file != nil { savedOffsets[current] = editor.sourceSelection.location }
        readGeneration += 1
        pendingRead?.cancel()
        let token = readGeneration
        pendingSelection = selection
        current = path
        file = nil
        preview = nil
        loaded = false
        edited = false
        saveBlocked = false
        window.title = url.lastPathComponent
        window.tab.title = Entry(path: path).title
        window.tab.toolTip = path
        updateHistoryButtons()
        timing.mark("Window title")
        let kind = FileKind(path)
        let target = MediaTarget(path.wikiComponent + (fragment.isEmpty ? "" : "#" + fragment.wikiComponent))
        let finish: ((OpenFile, PreparedSource)?) -> Void = { [weak self] item in
            guard let self, readGeneration == token && self.vault === vault else { return }
            timing.mark("Await note")
            let doc = item?.0
            pendingSelection = nil
            file = doc
            if let doc {
                view.show(path: path, fileKind: kind)
                view.layoutSubtreeIfNeeded()
                editor.load(doc.decoded.content, path: path, live: !prefersRaw, prepared: item?.1)
                headingOnDisk = editor.model.title
                if placeCaretAtEnd {
                    editor.focus(NSRange(location: editor.source.units, length: 0))
                } else if !fragment.isEmpty {
                    editor.jump(fragment)
                } else if let search {
                    findFirst(search)
                } else {
                    if let range = selection ?? savedOffsets[path].map({ NSRange(location: $0, length: 0) }) {
                        editor.focus(range, edit: false)
                    }
                    if !nav.isRenaming && !nav.treeFocused { window.makeFirstResponder(editor.text) }
                }
            } else {
                // Release the previous note's players, delegates and undo stack.
                editor.load("", path: "", live: false)
                let media = FilePreview(url: url, target: target, compact: false)
                media.onCopy = { [weak self] seconds in
                    copyString("[[/\(path.wikiComponent)#t=\(Int(seconds))]]")
                    self?.view.notice("Timestamp link copied")
                }
                preview = media
                view.show(path: path, view: media, fileKind: kind)
                if let model = media.content as? ModelView { window.makeFirstResponder(model.canvas) }
                if requestSource {
                    view.notice("This file is binary or has an unsupported encoding. Showing its preview.")
                }
            }
            view.layoutSubtreeIfNeeded()
            nav.revealPendingSelection()
            loaded = true
            timing.mark("Display file")
            prefs.set(path, forKey: key + "file")
            didLoad?()
        }
        if kind.editable || kind == .other || requestSource {
            view.prepareForRead()
            let request = DispatchWorkItem { [weak self] in
                let result: Result<(OpenFile, PreparedSource)?, Error> = Result {
                    if kind == .other || requestSource {
                        // Probe unknown extensions before treating a movie or archive as text.
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        let probe = try handle.read(upToCount: 8192) ?? Data()
                        if probe.contains(0) && !FileText.hasUnicodeBOM(probe) { return nil }
                    }
                    do {
                        let file = try OpenFile(url: url)
                        return (file, PreparedSource(file.decoded.content, markdown: kind == .markdown))
                    } catch StorageIssue.invalidEncoding { return nil }
                }
                DispatchQueue.main.async {
                    guard let self, self.readGeneration == token else { return }
                    self.pendingRead = nil
                    switch result {
                    case .success(let doc): finish(doc)
                    case .failure(let error):
                        self.view.show(
                            path: path,
                            view: EmptyPreview(
                                "Couldn’t open this file", detail: error.localizedDescription,
                                icon: "exclamationmark.triangle", button: "Try Again"
                            ) { [weak self] in self?.open(path, record: false) },
                            fileKind: kind)
                        self.nav.revealPendingSelection()
                        self.show(error)
                    }
                }
            }
            pendingRead = request
            // Start the file read before scrolling the outline. A large
            // expansion can lay out thousands of rows on the main thread.
            loading.async(execute: request)
            nav.select(path, deferExpansion: true)
            timing.mark("Select navigation row")
        } else {
            nav.select(path)
            finish(nil)
        }
    }

    private func findFirst(_ term: String) {
        guard let target = editor.selectSearchMatch(term) else { return }
        target.showFindIndicator(for: target.selectedRange())
    }
    private func updateHistoryButtons() {
        view.back.isEnabled = history.canNavigate(back: true)
        view.forward.isEnabled = history.canNavigate(back: false)
    }
    func updateHistoryPaths(_ transform: (String) -> String?) {
        let next = history.update(visit, paths: transform)
        updateHistoryButtons()
        if let next {
            if next.path != current {
                if let file, let vault, loaded, editor.markdown, current.parentPath == next.path.parentPath,
                    current.ext == next.path.ext
                {
                    // Nothing in the editor has changed. Keep the exact undo
                    // history, selection, folds, scroll position and widgets.
                    current = next.path
                    let url = vault.url(current)
                    file.retarget(url)
                    editor.retargetNote(current)
                    resetHeading(editor.currentHeading)
                    window.title = url.lastPathComponent
                    window.tab.title = Entry(path: current).title
                    window.tab.toolTip = current
                    nav.select(current, reveal: false)
                } else {
                    open(next.path, record: false, asSource: next.selection != nil, selection: next.selection)
                }
            }
        } else if let vault {
            // The active file was trashed. Keep the folder session and its
            // filtered history. Invalidate pending reads before clearing the tab.
            readGeneration += 1
            pendingRead?.cancel()
            pendingRead = nil
            pendingSelection = nil
            autoSave?.cancel()
            autoSave = nil
            resetHeading()
            file = nil
            preview = nil
            current = ""
            loaded = false
            edited = false
            saveBlocked = false
            nav.select("", reveal: false)
            showEmptyTab(in: vault, blank: true)
        }
        savedOffsets = Dictionary(
            savedOffsets.compactMap { path, offset in transform(path).map { ($0, offset) } },
            uniquingKeysWith: { _, second in second })
    }
    func canNavigate(back: Bool) -> Bool {
        window.attachedSheet == nil && NSApp.modalWindow == nil && history.canNavigate(back: back)
    }
    func navigate(back: Bool) {
        guard let vault, canNavigate(back: back), flush() else { return }
        let destination = history.move(back: back, leaving: visit) { self.fileURL($0, notify: false) }
        guard let (next, url) = destination else {
            updateHistoryButtons()
            return
        }
        load(next.path, url: url, in: vault, asSource: next.selection != nil, selection: next.selection)
    }
    func follow(_ target: String) {
        guard let vault else { return }
        let anchor = MediaTarget(target)
        let destination = vault.destination(target, from: current)
        if let url = destination.url {
            if !NSWorkspace.shared.open(url) { view.notice("Couldn’t open \(url.absoluteString)") }
            return
        }
        guard let path = destination.path else {
            if !anchor.file.contains("/") && !anchor.file.contains(":")
                && (anchor.file.ext.isEmpty || FileKind(anchor.file) == .markdown),
                !testing,
                alert(
                    "Create “\(anchor.file)”?", "There’s no matching note in this folder.",
                    buttons: ["Create Note", "Cancel"]) == 0
            {
                create(in: current.parentPath, proposed: anchor.file)
            } else {
                view.notice("Couldn’t find \(anchor.file)")
            }
            return
        }
        open(path, fragment: anchor.fragment)
    }
    private func didEdit(_ next: String) {
        guard let file else { return }
        if !editor.undo.isUndoing && !editor.undo.isRedoing { creations.discardRedo() }
        headingWork?.cancel()
        headingChanged = editor.markdown
        edited = true
        guard !saveBlocked else { return }
        autoSave?.cancel()
        let work = DispatchWorkItem { [weak self, weak file] in
            guard let self, let file, self.file === file else { return }
            file.scheduleSave(next) { [weak self] error in
                guard let self, self.file === file, self.edited else { return }
                if let error {
                    if error is StorageIssue {
                        self.reviewExternalChange()
                    } else if !self.saveBlocked {
                        self.saveBlocked = true
                        self.show(error)
                    }
                } else if self.editor.source.utf8.elementsEqual(next.utf8) {
                    self.saved()
                }
            }
        }
        autoSave = work
        // Coalesce callbacks from one event, then start a coordinated write
        // immediately. Navigation drains pending edits synchronously.
        DispatchQueue.main.async(execute: work)
    }
    private func saved() {
        edited = false
        saveBlocked = false
        session?.saved(in: self)
        guard headingChanged else { return }
        headingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.applyHeading() }
        headingWork = work
        // Persist the body immediately. Wait for a pause before moving a file
        // so a cloud provider doesn't receive a rename for every keystroke.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
    private func resetHeading(_ heading: String? = nil) {
        headingWork?.cancel()
        headingWork = nil
        headingChanged = false
        headingOnDisk = heading
    }
    func insertInitialHeading(_ patch: TextPatch) {
        editor.replace(patch.range, with: patch.text, reveal: false)
        // The user chose the filename explicitly. Don't slugify it on save.
        resetHeading(editor.currentHeading)
        _ = flush(updateName: false)
    }
    private func applyHeading() {
        guard headingChanged, !edited, !saveBlocked, loaded, let file, editor.markdown,
            editor.path == current, !editor.text.hasMarkedText()
        else { return }
        let previous = headingOnDisk
        let heading = editor.currentHeading
        resetHeading(heading)
        guard let heading, previous != heading,
            let name = Markdown.filename(for: heading, extension: current.ns.pathExtension)
        else { return }
        let destination = current.parentPath.ns.appendingPathComponent(name)
        guard destination != current else { return }
        guard session?.workspaces.contains(where: { $0.current == current && ($0.edited || $0.nav.isRenaming) }) != true
        else {
            view.notice("Finish the other edit before renaming this note.")
            return
        }
        relocate(Entry(path: current), to: destination, matching: file)
    }

    private func reviewExternalChange() {
        guard !saveBlocked else { return }
        saveBlocked = true
        autoSave?.cancel()
        if !edited {
            view.notice("This file was moved or removed outside Zirconia.")
        } else if !testing && window.attachedSheet == nil && NSApp.modalWindow == nil {
            _ = flush()
        }
    }

    private func commitFieldEdit() -> Bool {
        guard editor.frontmatter?.finishEditing() != false else { return false }
        if let responder = window.firstResponder as? NSTextView, responder.isFieldEditor,
            responder.isDescendant(of: editor.text)
        {
            window.makeFirstResponder(editor.text)
        }
        return true
    }

    @discardableResult func flush(updateName: Bool = true) -> Bool {
        guard commitFieldEdit() else { return false }
        editor.finishCalculations()
        autoSave?.cancel()
        defer { if updateName { applyHeading() } }
        guard edited, let file else { return true }
        do {
            try file.save(editor.source)
            saved()
            return true
        } catch let issue as StorageIssue {
            if testing { return false }
            window.makeKeyAndOrderFront(nil)
            let choice = alert(
                "Review changes to \(file.url.lastPathComponent)", issue.localizedDescription,
                buttons: ["Keep Editing", "Reload from Disk", "Replace on Disk"])
            switch choice {
            case 1:
                guard FileManager.default.fileExists(atPath: file.url.path) else { return false }
                edited = false
                open(current, record: false, force: true)
                return true
            case 2:
                do {
                    try file.save(editor.source, overwrite: true)
                    saved()
                    return true
                } catch {
                    show(error)
                    return false
                }
            default: return false
            }
        } catch {
            show(error)
            return false
        }
    }
    func finishFileOperation() {
        pendingFileOperations -= 1
        if pendingFileOperations == 0 {
            let action = afterFileOperations
            afterFileOperations = nil
            action?()
            manager.fileOperationsFinished()
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if pendingFileOperations > 0 {
            view.notice("Finishing file operations before closing…")
            afterFileOperations = { [weak self] in
                // A subsequent Quit request now owns the save decision for all windows.
                guard let self, !self.manager.waitingToQuit else { return }
                self.window.performClose(nil)
            }
            return false
        }
        let canClose = flush()
        if canClose { storeState() }
        return canClose
    }
    func windowDidBecomeMain(_ notification: Notification) { manager.focused(self) }

    func windowWillClose(_ notification: Notification) {
        shutdown()
        manager.closed(self)
    }

    func shutdown() {
        iconPopover?.close()
        view.toolbar.palette?.close()
        view.header.stopTracking()
        resetHeading()
        readGeneration += 1
        pendingRead?.cancel()
        pendingRead = nil
        autoSave?.cancel()
        didLoad = nil
        afterFileOperations = nil
        preview?.removeFromSuperview()
        session?.detach(self)
        session = nil
        file = nil
        preview = nil
        window.delegate = nil
        window.contentView = nil
    }
}
