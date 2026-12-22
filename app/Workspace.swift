import AppKit

final class Workspace: NSObject, NSWindowDelegate {
    let window: NSWindow
    let view: WorkspaceView
    unowned let manager: WorkspaceManager
    var prefs: UserDefaults { manager.prefs }
    var starter: URL { manager.starter }
    var scratch: URL? { manager.scratch }
    var testing: Bool { scratch != nil }
    private var prefersRaw: Bool
    let quick = QuickOpen()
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
    private var readGeneration = 0
    private var saveBlocked = false
    private struct Visit {
        let path: String
        let selection: NSRange?
    }
    // A second history command can arrive before the first read completes.
    private var pendingSelection: NSRange?
    private var visit: Visit {
        Visit(path: current, selection: file == nil ? pendingSelection : editor.sourceSelection)
    }
    private var previous = [Visit]()
    private var future = [Visit]()
    private var savedOffsets = [String: Int]()
    let attachments = DispatchQueue(label: "Zirconia.attachments", qos: .userInitiated)
    var importsInProgress = 0
    var afterImports: (() -> Void)?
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
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.backgroundColor = .page
        window.contentMinSize = NSSize(width: 760, height: 540)
        window.contentView = view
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
            view.inspectorVisible = source.view.inspectorVisible
            view.formatVisible = source.view.formatVisible
            view.sidebarWidth = source.view.sidebarWidth
            editor.fontSize = source.editor.fontSize
        } else {
            view.sidebarVisible = !prefs.bool(forKey: "hideSidebar")
            view.inspectorVisible = !prefs.bool(forKey: "hideInspector")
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
        openStarter()
    }
    func openStarter() {
        do {
            if !FileManager.default.fileExists(atPath: starter.path) { try Starter.install(at: starter) }
            _ = use(starter)
        } catch { show(error) }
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
        nav.context = { [weak self] item in self?.fileMenu(item) }
        nav.onSearchEnd = { [weak self] in if let self { self.window.makeFirstResponder(self.editor.text) } }
        nav.onSwitcher = { [weak self] button in self?.foldersMenu().show(below: button) }
        nav.newNote.run = { [weak self] in self?.create() }
        nav.newFolder.run = { [weak self] in self?.create(folder: true) }
        nav.toggle.run = { [weak self] in self?.toggleSidebar() }
        nav.open.run = { [weak self] in self?.chooseFolder() }
        nav.settings.run = { [weak self] in if let self { self.foldersMenu().show(below: self.nav.settings) } }
        view.showSidebar.run = nav.toggle.run
        updateHistoryButtons()
        view.back.run = { [weak self] in self?.navigate(back: true) }
        view.forward.run = { [weak self] in self?.navigate(back: false) }
        view.details.run = { [weak self] in self?.toggleInspector() }
        view.star.run = { [weak self] in if let self { self.favorite(self.current) } }
        view.mode.target = self
        view.mode.action = #selector(changeMode)
        view.menuButton.run = { [weak self] in
            if let self {
                self.fileMenu(self.current.isEmpty ? nil : Entry(path: self.current)).show(below: self.view.menuButton)
            }
        }
        view.toolbar.onLink = { [weak self] in self?.insertLink() }
        view.toolbar.onEmbed = { [weak self] in self?.insertLink(embed: true) }
        view.toolbar.onWebsite = { [weak self] in self?.website() }
        view.toolbar.onImport = { [weak self] in self?.importFiles() }
        let inspector = view.inspector
        inspector.onOpen = { [weak self] in self?.follow($0) }
        inspector.onFold = { [weak self] in self?.editor.toggle($0) }
        inspector.onAnchor = { [weak self] h in self?.editor.focus(NSRange(location: h.start, length: 0), edit: false) }
        inspector.onSearch = { [weak self] query in self?.searchVault(query) }
        editor.onSearch = inspector.onSearch
        inspector.onProperty = { [weak self] field in self?.editor.changeProperty(field) }
        inspector.onIcon = { [weak self] in if let self { self.customIcon(Entry(path: self.current)) } }
        inspector.onBacklink = { [weak self] entry in self?.open(entry.path, search: entry.target) }

        editor.onChanged = { [weak self] text in self?.didEdit(text) }
        editor.onParsed = { [weak self] in
            self?.view.inspector.rebuild()
            self?.view.updatePosition()
        }
        editor.onPosition = { [weak self] in self?.view.updatePosition() }
        editor.onOpen = inspector.onOpen
        editor.onAttachments = { [weak self] items in self?.attach(items) }
        editor.onWiki = { [weak self] range in self?.insertLink(range: range) }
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
            default: return nil
            }
        }
    }

    @objc private func changeMode() { setLive(view.mode.selectedSegment == 0) }
    func toggleEditorMode() {
        setLive(current.supportsSourcePreview ? file != nil : !editor.live)
    }
    func setLive(_ on: Bool) {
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
        prefs.set(!view.sidebarVisible, forKey: "hideSidebar")
        prefs.set(!view.inspectorVisible, forKey: "hideInspector")
        prefs.set(!view.formatVisible, forKey: "hideToolbar")
        prefs.set(prefersRaw, forKey: "raw")
    }

    @discardableResult func use(_ root: URL, path: String? = nil, copying source: Workspace? = nil) -> Bool {
        guard flush() else { return false }
        do {
            let nextSession = try manager.session(for: root)
            let next = nextSession.vault
            storeState()
            readGeneration += 1
            session?.detach(self)
            session = nextSession
            previous = []
            future = []
            updateHistoryButtons()
            savedOffsets = [:]
            pendingSelection = nil
            current = ""
            file = nil
            preview = nil
            loaded = false
            let sample = next.root == starter.standardizedFileURL.resolvingSymlinksInPath()
            prefs.set(next.root.path, forKey: "lastFolder")
            var recent = prefs.stringArray(forKey: "recent") ?? []
            recent.removeAll { $0 == next.root.path }
            recent.insert(next.root.path, at: 0)
            prefs.set(Array(recent.prefix(12)), forKey: "recent")
            let icons = prefs.data(forKey: key + "icons").flatMap {
                try? JSONDecoder().decode([String: FileIcon].self, from: $0)
            }
            nav.icons = icons ?? (sample ? Starter.icons : [:])
            nav.favorites = prefs.stringArray(forKey: key + "favorites") ?? (sample ? Starter.pinned : [])
            let expanded = prefs.stringArray(forKey: key + "expanded") ?? (sample ? Starter.expanded : [])
            nav.use(next, expanded: expanded)
            nextSession.attach(self)
            let initial = path ?? source?.current ?? prefs.string(forKey: key + "file") ?? (sample ? Starter.home : "")
            if !initial.isEmpty && (path != nil || isLocalFile(next.url(initial))) {
                let selection = source?.current == initial ? source?.visit.selection : nil
                open(initial, asSource: selection != nil, selection: selection)
            } else {
                editor.load("", path: "", live: false)
                window.representedURL = nil
                let placeholder = EmptyPreview(
                    next.root.lastPathComponent,
                    detail: "Choose a file in the sidebar or press ⌘P to find one.", icon: "folder", button: "New Note"
                ) { [weak self] in self?.create() }
                view.show(path: "", view: placeholder, fileKind: .other, favorite: false)
                window.title = next.root.lastPathComponent + " — Zirconia"
                view.inspector.isHidden = true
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

    func checkExternalChange() {
        guard let file else { return }
        file.checkExternalChange { [weak self] changed in
            guard let self, self.file === file, changed else { return }
            self.commitFieldEdit()
            if self.edited || !FileManager.default.fileExists(atPath: file.url.path) {
                self.autoSave?.cancel()
                self.view.saveStatus("Disk changed", symbolName: "exclamationmark.triangle")
                self.saveBlocked = true
            } else {
                self.open(self.current, record: false, force: true, selection: self.editor.sourceSelection)
            }
        }
    }

    func fileURL(_ path: String, notify: Bool) -> URL? {
        guard let vault, !path.isEmpty else { return nil }
        let url = vault.url(path)
        guard vault.relative(url) == path else {
            if notify { view.notice("Choose a file inside the vault.") }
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
        if record && !current.isEmpty && current != path {
            previous.append(visit)
            if previous.count > 200 { previous.removeFirst() }
            future.removeAll()
        }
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
        let requestSource = path.supportsSourcePreview && asSource
        if file != nil { savedOffsets[current] = editor.sourceSelection.location }
        readGeneration += 1
        let token = readGeneration
        pendingSelection = selection
        current = path
        file = nil
        preview = nil
        loaded = false
        edited = false
        saveBlocked = false
        window.isDocumentEdited = false
        window.representedURL = url
        window.title = "\(url.lastPathComponent) — \(vault.root.lastPathComponent)"
        updateHistoryButtons()
        nav.select(path)
        let kind = FileKind(path)
        let target = MediaTarget(path.wikiComponent + (fragment.isEmpty ? "" : "#" + fragment.wikiComponent))
        let finish: ((OpenFile, PreparedSource)?) -> Void = { [weak self] item in
            guard let self, readGeneration == token && self.vault === vault else { return }
            let doc = item?.0
            let favorite = nav.favorites.contains(path)
            pendingSelection = nil
            file = doc
            if let doc {
                view.show(path: path, fileKind: kind, favorite: favorite)
                view.layoutSubtreeIfNeeded()
                editor.load(doc.decoded.content, path: path, live: !prefersRaw, prepared: item?.1)
                view.updatePosition()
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
                    window.makeFirstResponder(editor.text)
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
                view.show(path: path, view: media, fileKind: kind, favorite: favorite)
                if requestSource {
                    view.notice("This file is binary or has an unsupported encoding. Showing its preview.")
                }
            }
            view.inspector.show(path: path, vault: vault, note: doc != nil && kind == .markdown)
            view.layoutSubtreeIfNeeded()
            loaded = true
            prefs.set(path, forKey: key + "file")
            didLoad?()
        }
        if kind.editable || kind == .other || requestSource {
            view.show(path: path, view: Panel(fill: .page), fileKind: kind, favorite: nav.favorites.contains(path))
            loading.async { [weak self] in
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
                    switch result {
                    case .success(let doc): finish(doc)
                    case .failure(let error):
                        self.view.show(
                            path: path,
                            view: EmptyPreview(
                                "Couldn’t open this file", detail: error.localizedDescription,
                                icon: "exclamationmark.triangle", button: "Try Again"
                            ) { [weak self] in self?.open(path, record: false) },
                            fileKind: kind, favorite: self.nav.favorites.contains(path))
                        self.show(error)
                    }
                }
            }
        } else {
            finish(nil)
        }
    }

    private func findFirst(_ term: String) {
        let match = editor.source.ns.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
        if match.location != NSNotFound {
            editor.focus(match)
            editor.text.showFindIndicator(for: editor.text.selectedRange())
        }
    }
    private func updateHistoryButtons() {
        view.back.isEnabled = !previous.isEmpty
        view.forward.isEnabled = !future.isEmpty
    }
    func updateHistoryPaths(_ transform: (String) -> String?) {
        func updated(_ entry: Visit) -> Visit? {
            transform(entry.path).map { Visit(path: $0, selection: entry.selection) }
        }
        previous = previous.compactMap(updated)
        future = future.compactMap(updated)
        updateHistoryButtons()
        if let next = updated(visit) {
            if next.path != current {
                open(next.path, record: false, asSource: next.selection != nil, selection: next.selection)
            }
        } else if let vault {
            // The displayed file was trashed. Show the same folder's empty state or first note.
            use(vault.root, path: "")
        }
        savedOffsets = Dictionary(
            savedOffsets.compactMap { path, offset in transform(path).map { ($0, offset) } },
            uniquingKeysWith: { _, second in second })
    }
    func canNavigate(back: Bool) -> Bool {
        window.attachedSheet == nil && NSApp.modalWindow == nil && !(back ? previous : future).isEmpty
    }
    func navigate(back: Bool) {
        guard let vault, canNavigate(back: back), flush() else { return }
        // Missing files must not add a duplicate of the current note to the opposite stack.
        while let next = back ? previous.popLast() : future.popLast() {
            guard next.path != current, let url = fileURL(next.path, notify: false) else { continue }
            if back { future.append(visit) } else { previous.append(visit) }
            load(next.path, url: url, in: vault, asSource: next.selection != nil, selection: next.selection)
            return
        }
        updateHistoryButtons()
    }
    func follow(_ target: String) {
        guard let vault else { return }
        let anchor = MediaTarget(target)
        if anchor.isRemote || target.lowercased().hasPrefix("mailto:") {
            if let url = URL(string: target) { NSWorkspace.shared.open(url) }
            return
        }
        guard let path = vault.resolve(target, from: current) else {
            if !anchor.file.contains("/") && !anchor.file.contains(":")
                && (anchor.file.ext.isEmpty || FileKind(anchor.file) == .markdown),
                !testing,
                alert(
                    "Create “\(anchor.file)”?", "There’s no matching note in this vault.",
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
        edited = true
        window.isDocumentEdited = true
        if saveBlocked {
            view.saveStatus("Review changes", symbolName: "exclamationmark.triangle")
            return
        }
        view.saveStatus("Editing", symbolName: "pencil")
        autoSave?.cancel()
        let work = DispatchWorkItem { [weak self, weak file] in
            guard let self, let file, self.file === file else { return }
            self.view.saveStatus("Saving…", symbolName: "arrow.triangle.2.circlepath")
            file.scheduleSave(next) { [weak self] error in
                guard let self, self.file === file, self.edited else { return }
                if let error {
                    self.saveBlocked = true
                    self.view.saveStatus("Save failed", symbolName: "exclamationmark.triangle")
                    self.view.notice(error.localizedDescription + " Use ⌘S to review.")
                } else if self.editor.source.utf8.elementsEqual(next.utf8) {
                    self.saved()
                }
            }
        }
        autoSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }
    private func saved() {
        edited = false
        saveBlocked = false
        window.isDocumentEdited = false
        view.saveStatus("Saved")
        session?.saved(in: self)
    }

    private func commitFieldEdit() {
        if let responder = window.firstResponder as? NSTextView, responder.isFieldEditor,
            responder.isDescendant(of: editor.text)
        {
            window.makeFirstResponder(editor.text)
        }
    }

    @discardableResult func flush() -> Bool {
        commitFieldEdit()
        autoSave?.cancel()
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
                buttons: ["Save a Copy…", "Cancel", "Reload from Disk", "Replace on Disk"])
            switch choice {
            case 0:
                guard saveCopy() else { return false }
                edited = false
                window.isDocumentEdited = false
                open(current, record: false, force: true)
                return true
            case 2:
                guard FileManager.default.fileExists(atPath: file.url.path) else { return false }
                edited = false
                window.isDocumentEdited = false
                open(current, record: false, force: true)
                return true
            case 3:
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
    @discardableResult func saveCopy() -> Bool {
        guard let file else { return false }
        let panel = NSSavePanel()
        panel.nameFieldStringValue =
            file.url.deletingPathExtension().lastPathComponent + " copy." + file.url.pathExtension
        panel.directoryURL = file.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try file.decoded.data(editor.source).write(to: url, options: .atomic)
            view.notice("Copy saved")
            return true
        } catch {
            show(error)
            return false
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if importsInProgress > 0 {
            view.notice("Finishing the file import before closing…")
            afterImports = { [weak self] in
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
        readGeneration += 1
        autoSave?.cancel()
        didLoad = nil
        afterImports = nil
        preview?.removeFromSuperview()
        session?.detach(self)
        session = nil
        file = nil
        preview = nil
        window.delegate = nil
        window.contentView = nil
    }
}
