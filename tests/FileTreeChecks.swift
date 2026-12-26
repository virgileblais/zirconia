import AppKit
import ZirconiaCore
import ZirconiaShared
import ZirconiaStorage

private final class ResultDestinations: NSWorkspace {
    var finder: [URL] = []
    var terminal: [URL] = []
    override func activateFileViewerSelecting(_ fileURLs: [URL]) { finder = fileURLs }
    override func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? {
        precondition(bundleIdentifier == "com.apple.Terminal")
        return URL(fileURLWithPath: "/Terminal.app")
    }
    override func open(
        _ urls: [URL], withApplicationAt applicationURL: URL, configuration: NSWorkspace.OpenConfiguration,
        completionHandler: (@Sendable (NSRunningApplication?, Error?) -> Void)? = nil
    ) {
        precondition(applicationURL.path == "/Terminal.app")
        terminal = urls
    }
}

@MainActor private final class OutlineDrag: NSObject, NSDraggingInfo {
    let tree: NSOutlineView
    let draggingLocation: NSPoint
    let draggingPasteboard = NSPasteboard.withUniqueName()
    init(_ tree: NSOutlineView, from row: Int, at point: NSPoint) {
        self.tree = tree
        draggingLocation = point
        super.init()
        let writer = tree.dataSource!.outlineView!(tree, pasteboardWriterForItem: tree.item(atRow: row)!)!
        precondition(draggingPasteboard.writeObjects([writer]))
    }
    var draggingDestinationWindow: NSWindow? { tree.window }
    var draggingSource: Any? { tree }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        var stop: ObjCBool = false
        let item = NSDraggingItem(pasteboardWriter: draggingPasteboard.pasteboardItems!.first!)
        block(item, 0, &stop)
    }
}

/// Real outline events and file operations in a hidden window. All files,
/// preferences and Trash destinations are private to this test run.
@MainActor final class FileTreeChecks {
    private let manager = WorkspaceManager(testing: true)
    private lazy var app = manager.makeWorkspace()
    private lazy var directory = manager.scratch!.appendingPathComponent("Files")
    private lazy var tree = app.nav.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSOutlineView }.first!
    private let files = FileManager.default

    private func url(_ path: String) -> URL { directory.appendingPathComponent(path) }
    private func exists(_ path: String) -> Bool { files.fileExists(atPath: url(path).path) }
    private func wait(for message: String, until ready: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !ready() && deadline.timeIntervalSinceNow > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard ready() else { throw AppError("Timed out waiting for \(message)") }
    }

    func run() throws {
        defer {
            _ = manager.prepareToQuit()
            try? files.removeItem(at: manager.scratch!)
        }
        for path in ["A", "B"] {
            try files.createDirectory(at: url(path), withIntermediateDirectories: true)
        }
        for path in ["A/Child.md", "C.md", "D.md", "E.md"] {
            try Data(path.utf8).write(to: url(path))
        }
        precondition(app.use(directory, blank: true))
        app.window.contentView?.layoutSubtreeIfNeeded()
        try wait(for: "the file tree") { self.tree.numberOfRows == 5 }
        app.nav.expandFolders(["A"])
        try wait(for: "the expanded folder") { self.tree.numberOfRows == 6 }
        try testDoubleClickRename()
        try testDragHover()
        try testRangeSelection()
        try testExternalDrag()
        try testMoves()
        try testClipboard()
        try testCreationHistory()
        try testCreationSafety()
        try testUntitledRename()
        try testPropertySave()
        testInvalidActions()
        try testTreeMenu()
        try testResultMenus()
        print("File tree checks passed")
    }

    private func testDoubleClickRename() throws {
        for path in ["A/Child.md", "A", "C.md"] {
            let row = app.nav.row(for: path)!
            let cell = tree.view(atColumn: 0, row: row, makeIfNecessary: true) as! FileRow
            cell.layoutSubtreeIfNeeded()
            let point = NSPoint(x: cell.name.frame.minX + 3, y: cell.name.frame.midY)
            let doubleClick = NSEvent.mouseEvent(
                with: .leftMouseDown, location: cell.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: app.window.windowNumber,
                context: nil, eventNumber: 2, clickCount: 2, pressure: 1)!
            tree.mouseDown(with: doubleClick)
            guard app.nav.renamingPath == path, let editor = app.window.firstResponder as? NSTextView,
                editor.isFieldEditor
            else { throw AppError("Double-click did not edit \(path)") }
            precondition(
                editor.string.slice(editor.selectedRange()) == path.ns.lastPathComponent.ns.deletingPathExtension)
            app.nav.cancelRename()
            precondition(!app.nav.isRenaming && exists(path))
        }
    }

    private func mouse(_ type: NSEvent.EventType, at path: String, shift: Bool = false) -> NSEvent {
        let row = app.nav.row(for: path)!
        let cell = tree.frameOfCell(atColumn: 0, row: row)
        return NSEvent.mouseEvent(
            with: type, location: tree.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil),
            modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: app.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }

    private func click(_ path: String, shift: Bool = false) {
        if shift {
            tree.mouseDown(with: mouse(.leftMouseDown, at: path, shift: true))
        } else {
            // AppKit's ordinary tracking loop requires an active onscreen
            // window. Deliver its selection and action in this hidden host.
            app.window.makeFirstResponder(tree)
            tree.selectRowIndexes(IndexSet(integer: app.nav.row(for: path)!), byExtendingSelection: false)
            precondition(tree.sendAction(tree.action, to: tree.target))
        }
    }

    private func testDragHover() throws {
        let nav = app.nav
        let a = tree.item(atRow: nav.row(for: "A")!)!
        let b = tree.item(atRow: nav.row(for: "B")!)!
        tree.collapseItem(a)
        let point = mouse(.leftMouseDragged, at: "B").locationInWindow
        let row = tree.view(atColumn: 0, row: nav.row(for: "B")!, makeIfNecessary: true)!
        let moved = NSPoint(x: point.x + 16, y: point.y)
        let drag = OutlineDrag(tree, from: nav.row(for: "D.md")!, at: point)
        defer { drag.draggingPasteboard.releaseGlobally() }
        precondition(tree.wantsPeriodicDraggingUpdates())
        precondition(tree.draggingEntered(drag) == .move)
        precondition(tree.draggingUpdated(drag) == .move)
        try wait(for: "the drag highlight") {
            _ = self.tree.draggingUpdated(drag)
            return row.layer?.animation(forKey: "folderHover") != nil
        }
        precondition(!tree.isItemExpanded(b))
        tree.draggingExited(drag)
        precondition(row.layer?.animation(forKey: "folderHover") == nil)
        tree.draggingEnded(drag)
        precondition(nav.outlineView(tree, shouldExpandItem: b))
        nav.trackDrop("B", at: point, now: 0)
        tree.expandItem(b)  // AppKit must not open this folder on its own.
        precondition(!tree.isItemExpanded(b))
        nav.trackDrop("B", at: moved, now: 0.5)
        nav.trackDrop("B", at: moved, now: 1.05)
        precondition(row.layer?.animation(forKey: "folderHover") == nil)
        nav.trackDrop("B", at: moved, now: 1.2)
        precondition(!tree.isItemExpanded(b) && row.layer?.animation(forKey: "folderHover") != nil)
        nav.trackDrop(nil, at: moved, now: 1.4)
        precondition(row.layer?.animation(forKey: "folderHover") == nil)
        nav.trackDrop("B", at: moved, now: 2)
        nav.trackDrop("B", at: moved, now: 2.7)
        let other = mouse(.leftMouseDragged, at: "A").locationInWindow
        nav.trackDrop("A", at: other, now: 2.8)
        nav.trackDrop("A", at: other, now: 3.3)
        precondition(!tree.isItemExpanded(a) && !tree.isItemExpanded(b))
        nav.trackDrop("A", at: NSPoint(x: other.x + 1, y: other.y), now: 3.51)
        precondition(!tree.isItemExpanded(a))
        nav.trackDrop("A", at: other, now: 3.9)
        tree.draggingEnded(drag)
        precondition(nav.outlineView(tree, shouldExpandItem: b))
        precondition(tree.isItemExpanded(a) && !tree.isItemExpanded(b))
        try wait(for: "the spring-loaded folder") { nav.row(for: "A/Child.md") != nil }
    }

    private func testRangeSelection() throws {
        let notes = ["C.md", "D.md", "E.md"]
        click("C.md")
        click("E.md", shift: true)
        try wait(for: "the clicked note") { self.app.loaded }
        precondition(app.current == "C.md" && app.nav.treeFocused)
        precondition(app.nav.selectedEntries.map(\.path) == notes)
        click("D.md", shift: true)
        precondition(app.nav.selectedEntries.map(\.path) == ["C.md", "D.md"])
        click("A/Child.md", shift: true)
        precondition(app.nav.selectedEntries.map(\.path) == ["A/Child.md", "B", "C.md"])
        click("E.md")
        try wait(for: "the last note") { self.app.loaded && self.app.current == "E.md" }
        click("C.md", shift: true)
        precondition(app.trashSelection.map(\.path) == notes && app.current == "E.md")
        let selected = tree.menu(for: mouse(.rightMouseDown, at: "D.md"))!
        let outside = tree.menu(for: mouse(.rightMouseDown, at: "A"))!
        precondition(selected.item(withTitle: "Rename") == nil && outside.item(withTitle: "Rename") != nil)
        try Data().write(to: url("Added.md"))
        app.nav.refreshRoot()
        try wait(for: "an outline refresh") { self.app.nav.row(for: "Added.md") != nil }
        precondition(app.nav.selectedEntries.map(\.path) == notes)
        click("C.md")
        click("A", shift: true)
        precondition(app.nav.selectedEntries.map(\.path) == ["A", "A/Child.md", "B", "Added.md", "C.md"])
        precondition(FileSelection(app.trashSelection).items.map(\.path) == ["A", "B", "Added.md", "C.md"])
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: app.window.windowNumber,
            context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        tree.keyDown(with: key)
        precondition(!exists("A") && !exists("B") && !exists("Added.md") && !exists("C.md"))
        precondition(exists("D.md") && exists("E.md") && app.current.isEmpty)
    }

    private func testExternalDrag() throws {
        let pdf = "Proof #1 – 色.pdf"
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 72, height: 72))
        let data = page.dataWithPDF(inside: page.bounds)
        try data.write(to: url(pdf))
        app.nav.refreshRoot()
        try wait(for: "the PDF row") { self.app.nav.row(for: pdf) != nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for paths in [[pdf], ["D.md", "E.md", pdf]] {
            board.clearContents()
            let writers = paths.compactMap { path in
                app.nav.outlineView(tree, pasteboardWriterForItem: tree.item(atRow: app.nav.row(for: path)!)!)
            }
            precondition(board.writeObjects(writers))
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            precondition(urls?.map(\.path) == paths.map { url($0).standardizedFileURL.resolvingSymlinksInPath().path })
            precondition((try? Data(contentsOf: urls!.last!)) == data && app.nav.dragSources(from: board) == paths)
        }
        board.clearContents()
        precondition(board.writeObjects([url(pdf) as NSURL]) && app.nav.dragSources(from: board) == nil)
    }

    private func testMoves() throws {
        let nav = app.nav
        for path in ["Source/Sub", "Destination"] {
            try files.createDirectory(at: url(path), withIntermediateDirectories: true)
        }
        try Data("child".utf8).write(to: url("Source/Sub/Note.md"))
        try Data("existing".utf8).write(to: url("Destination/D.md"))
        nav.refreshRoot()
        try wait(for: "the move destinations") { nav.row(for: "Source") != nil }
        nav.expandFolders(["Source", "Source/Sub"])
        try wait(for: "the nested file") { nav.row(for: "Source/Sub/Note.md") != nil }
        let paths = ["Source", "Source/Sub", "Source/Sub/Note.md", "D.md"]
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writers = paths.compactMap { path in
            nav.outlineView(tree, pasteboardWriterForItem: tree.item(atRow: nav.row(for: path)!)!)
        }
        precondition(board.writeObjects(writers) && nav.dragSources(from: board) == paths)
        precondition(nav.dropMoves(paths, in: "Source/Sub") == nil)
        precondition(!nav.drop(paths, in: "Destination"))
        precondition(exists("Source/Sub/Note.md") && exists("D.md") && !exists("Destination/Source"))
        precondition((try? Data(contentsOf: url("Destination/D.md"))) == Data("existing".utf8))
        try files.removeItem(at: url("Destination/D.md"))
        let other = manager.makeWorkspace()
        precondition(other.use(directory, path: "Source/Sub/Note.md"))
        app.open("D.md")
        try wait(for: "both editors") { self.app.loaded && other.loaded }
        nav.icons["D.md"] = FileIcon(symbol: "bookmark", color: "yellow")
        app.favorite("Source/Sub/Note.md")
        other.editor.replace(NSRange(location: 0, length: 5), with: "edited")
        precondition(nav.drop(paths, in: "Destination"))
        precondition(app.current == "Destination/D.md" && other.current == "Destination/Source/Sub/Note.md")
        precondition(!exists("Source") && !exists("D.md") && exists("Destination/D.md"))
        precondition((try? Data(contentsOf: url(other.current))) == Data("edited".utf8))
        precondition(other.nav.icons[app.current]?.symbol == "bookmark" && nav.favorites.contains(other.current))
        try wait(for: "the moved files") { self.app.loaded && other.loaded && nav.row(for: other.current) != nil }
        other.window.close()
    }

    private func testClipboard() throws {
        let nav = app.nav
        let board = manager.clipboard.board
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        func perform(_ action: Selector) {
            precondition(app.window.firstResponder === tree && tree.tryToPerform(action, with: nil))
        }
        precondition(board.name != .general && !tree.validateUserInterfaceItem(paste))
        click("Destination/D.md")
        click("Destination/Source", shift: true)
        perform(#selector(NSText.copy(_:)))
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        precondition(urls?.map(\.lastPathComponent) == ["Source", "D.md"])
        precondition(tree.validateUserInterfaceItem(paste))
        app.pasteFiles(in: "Destination/Source/Sub")
        precondition(app.pendingFileOperations == 0 && !exists("Destination/Source/Sub/Source"))
        let rootMenu = app.fileMenu([])
        rootMenu.performActionForItem(at: rootMenu.indexOfItem(withTitle: "Paste"))
        try wait(for: "pasting into the root") { self.app.pendingFileOperations == 0 && nav.row(for: "D.md") != nil }
        precondition(exists("Source/Sub/Note.md") && exists("Destination/D.md") && exists("Destination/Source"))
        precondition((try? Data(contentsOf: url("Source/Sub/Note.md"))) == Data("edited".utf8))
        tree.deselectAll(nil)
        perform(#selector(NSText.paste(_:)))
        try wait(for: "a second copy") { self.app.pendingFileOperations == 0 && nav.row(for: "D 2.md") != nil }
        precondition(exists("Source 2/Sub/Note.md") && exists("D.md") && exists("D 2.md"))

        click("D 2.md")
        click("D.md", shift: true)
        perform(#selector(NSText.cut(_:)))
        precondition(exists("D.md") && exists("D 2.md"))
        board.clearContents()
        board.setString("unrelated", forType: .string)
        precondition(!tree.validateUserInterfaceItem(paste))
        app.pasteFiles(in: "Source")
        precondition(exists("D.md") && exists("D 2.md") && !exists("Source/D.md"))
        let menu = tree.menu(for: mouse(.rightMouseDown, at: "D.md"))!
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Cut"))
        app.pasteFiles(in: "Destination")
        precondition(exists("D 2.md") && exists("D.md") && app.canPasteFiles)
        try Data("replacement".utf8).write(to: url("D.md"), options: .atomic)
        app.pasteFiles(in: "Source")
        precondition(exists("D 2.md") && exists("D.md") && !exists("Source/D.md"))
        perform(#selector(NSText.cut(_:)))
        click("Source")
        perform(#selector(NSText.paste(_:)))
        precondition(exists("Source/D.md") && exists("Source/D 2.md") && !exists("D.md") && !exists("D 2.md"))
        precondition(!app.canPasteFiles && !tree.validateUserInterfaceItem(paste))
    }

    private func testCreationHistory() throws {
        precondition(app.use(directory, blank: true) && !app.canUndo(redo: false))
        app.create(in: "")
        let note = app.current
        precondition(exists(note) && app.canUndo(redo: false))
        app.undo(redo: false)
        precondition(!exists(note) && app.current.isEmpty && app.canUndo(redo: true))
        app.undo(redo: true)
        try wait(for: "the recreated note") { self.app.loaded && self.app.current == note }
        let editor = app.editor
        editor.replace(NSRange(location: 2, length: 0), with: "My Title")
        precondition(app.flush() && exists("my-title.md"))
        app.undo(redo: false)
        precondition(editor.source == "# " && exists("my-title.md"))
        app.undo(redo: false)
        precondition(!exists("my-title.md") && !exists(note) && app.current.isEmpty)
        app.undo(redo: true)
        try wait(for: "the renamed note") { self.app.loaded && self.app.current == "my-title.md" }
        editor.replace(NSRange(location: 2, length: 0), with: "\nBefore")
        app.create(folder: true, in: "")
        try wait(for: "the inline name") { self.app.nav.nameField?.currentEditor() != nil }
        precondition(app.canUndo(redo: false))
        app.undo(redo: false)
        precondition(!exists("untitled-1") && !app.nav.isRenaming && editor.source.hasSuffix("Before"))
        app.undo(redo: true)
        precondition(exists("untitled-1"))
        app.rename(Entry(path: "untitled-1", directory: true), to: "Moved")
        editor.replace(NSRange(location: editor.source.units, length: 0), with: "After")
        app.undo(redo: false)
        precondition(editor.source.hasSuffix("Before") && exists("Moved"))
        app.undo(redo: false)
        precondition(!exists("Moved") && editor.source.hasSuffix("Before"))
        app.undo(redo: false)
        precondition(editor.source == "# ")
        app.undo(redo: true)
        precondition(editor.source.hasSuffix("Before") && !exists("Moved"))
        app.undo(redo: true)
        precondition(editor.source.hasSuffix("Before") && exists("Moved"))
        app.undo(redo: true)
        precondition(editor.source.hasSuffix("After"))
    }

    private func testUntitledRename() throws {
        precondition(app.use(directory, blank: true))
        app.create(in: "")
        try wait(for: "the untitled file") { self.app.loaded && self.app.current == "untitled-1.md" }
        app.rename(Entry(path: app.current), to: "test.md")
        precondition(app.current == "test.md" && app.editor.source == "# Test" && app.flush())
        precondition((try? Data(contentsOf: url("test.md"))) == Data("# Test".utf8))
        app.undo(redo: false)
        precondition(app.editor.source == "# " && app.flush())
        app.undo(redo: true)
        precondition(app.editor.source == "# Test" && app.flush())

        let yaml = "---\r\ntags: [a]\r\n---\r\n"
        try files.createDirectory(at: url("Titles"), withIntermediateDirectories: false)
        for (index, example) in [
            (yaml + "Body", yaml + "# API Notes\r\n\r\nBody"), ("# My Heading\n", "# My Heading\n"),
            ("# \nBody\n", "# API Notes\nBody\n"), ("", "# API Notes\n\n"),
        ].enumerated() {
            let path = "Titles/untitled-\(index).md"
            try Data(example.0.utf8).write(to: url(path))
            app.rename(Entry(path: path), to: "API-notes")
            precondition((try? Data(contentsOf: url("Titles/API-notes.md"))) == Data(example.1.utf8))
            try files.removeItem(at: url("Titles/API-notes.md"))
        }
        app.create(in: "")
        app.rename(Entry(path: "untitled-1.md"), to: "Exact Name")
        try wait(for: "the newly renamed title") {
            self.app.loaded && self.app.current == "Exact Name.md" && self.app.editor.source == "# Exact Name"
        }
        precondition(app.flush() && exists("Exact Name.md"))
    }

    private func testPropertySave() throws {
        let source = "---\nname: 'Alice'\n---\n# Book\n\nText"
        try Data(source.utf8).write(to: url("Book.md"))
        app.open("Book.md")
        try wait(for: "the properties panel") { self.app.loaded && self.app.editor.frontmatter != nil }
        let field = try ViewChecks.editProperty("Alice", in: app.editor)
        field.insertText("Bob", replacementRange: field.selectedRange())
        precondition(app.flush())
        precondition(
            (try? Data(contentsOf: url("Book.md"))) == Data(source.replacingOccurrences(of: "Alice", with: "Bob").utf8))
        app.undo(redo: false)
        precondition(app.flush() && (try? Data(contentsOf: url("Book.md"))) == Data(source.utf8))
    }

    private func testInvalidActions() {
        let settings = manager.settings
        let editor = app.editor
        let text = editor.text
        let before = editor.source
        let backward = #selector(NSResponder.deleteBackward(_:))
        let forward = #selector(NSResponder.deleteForward(_:))
        precondition(settings.alertSounds.state == .on && text.playAlertSounds)
        settings.alertSounds.performClick(nil)
        precondition(!manager.prefs.playAlertSounds && !text.playAlertSounds)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        precondition(editor.textView(text, doCommandBy: backward) && !editor.textView(text, doCommandBy: forward))
        precondition(!editor.textView(text, shouldChangeTextIn: text.selectedRange(), replacementString: "\0"))
        text.setSelectedRange(NSRange(location: text.string.units, length: 0))
        precondition(editor.textView(text, doCommandBy: forward) && !editor.textView(text, doCommandBy: backward))
        precondition(editor.source == before)
        settings.alertSounds.performClick(nil)
        precondition(text.playAlertSounds && !editor.textView(text, doCommandBy: forward))
    }

    private func testTreeMenu() throws {
        let note = Entry(path: app.current)
        let other = Entry(path: "Exact Name.md")
        let folder = Entry(path: "Notes.v1", directory: true)
        let child = Entry(path: "Notes.v1/Child.md")
        try files.createDirectory(at: url(folder.path), withIntermediateDirectories: false)
        try Data("Inner".utf8).write(to: url(child.path))
        let single = app.fileMenu([other])
        let multiple = app.fileMenu([folder, child, note])
        for menu in [single, multiple, app.fileMenu([folder])] {
            let delete = menu.item(withTitle: "Delete")!
            precondition(
                delete.attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                    == .systemRed)
            precondition(menu.item(withTitle: "Duplicate")?.image != nil)
            for old in ["Add to Favorites", "Embed in Current Note", "Move…", "Move to Trash"] {
                precondition(menu.item(withTitle: old) == nil)
            }
        }
        precondition(single.item(withTitle: "Favorite")?.image != nil)
        single.performActionForItem(at: single.indexOfItem(withTitle: "Favorite"))
        precondition(app.nav.favorites.contains(other.path))
        let pinned = app.fileMenu([other])
        pinned.performActionForItem(at: pinned.indexOfItem(withTitle: "Unfavorite"))
        precondition(!app.nav.favorites.contains(other.path))
        app.copyFiles([other], cut: true)
        let clipboard = manager.clipboard.board.changeCount
        app.editor.replace(NSRange(location: app.editor.source.utf16.count, length: 0), with: " new")
        let latest = app.editor.source
        multiple.performActionForItem(at: multiple.indexOfItem(withTitle: "Duplicate"))
        try wait(for: "duplicate a folder and an edited file") { self.app.pendingFileOperations == 0 }
        precondition((try? Data(contentsOf: url("Book copy.md"))) == Data(latest.utf8))
        precondition((try? Data(contentsOf: url("Notes.v1 copy/Child.md"))) == Data("Inner".utf8))
        precondition(!exists("Notes.v1/Child copy.md"))
        app.duplicateFiles([note, child])
        try wait(for: "duplicate beside each source") { self.app.pendingFileOperations == 0 }
        precondition(exists("Book copy 2.md") && exists("Notes.v1/Child copy.md"))
        precondition(manager.clipboard.board.changeCount == clipboard && app.canPasteFiles)
        let duplicate = app.fileMenu([Entry(path: "Book copy.md")])
        duplicate.performActionForItem(at: duplicate.indexOfItem(withTitle: "Delete"))
        precondition(!exists("Book copy.md") && exists(note.path) && exists("Book copy 2.md"))
    }

    private func testResultMenus() throws {
        let folder = "Quartz & '🌿' #1"
        let note = folder + "/Quartz note.md"
        let other = folder + "/Quartz copy.md"
        let current = app.current
        let vault = app.vault!
        try files.createDirectory(at: url(folder), withIntermediateDirectories: false)
        try Data("text".utf8).write(to: url(note))
        try Data("content".utf8).write(to: url(other))
        try vault.scan()
        app.nav.refreshRoot()
        try wait(for: "the folder in the outline") { self.app.nav.row(for: folder) != nil }
        let system = ResultDestinations()
        for entry in [Entry(path: folder, directory: true), Entry(path: note)] {
            let menu = app.searchMenu(entry, using: system)!
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Reveal in Finder"))
            menu.performActionForItem(at: menu.indexOfItem(withTitle: "Open in Terminal"))
            precondition(system.finder.map(\.path) == [vault.url(entry.path).path])
            precondition(system.terminal.map(\.path) == [vault.url(folder).path])
        }
        for results in [app.nav.results, app.quick.results] {
            if results === app.nav.results {
                app.searchVault("quartz")
            } else {
                results.searchFiles("quartz", vault: vault, includeContents: true)
            }
            try wait(for: "the search menu results") { !results.isPending && results.matches.count == 3 }
            app.view.layoutSubtreeIfNeeded()
            results.layoutSubtreeIfNeeded()
            let scroll = results.subviews.compactMap { $0 as? NSScrollView }.first!
            let table = scroll.documentView as! NSTableView
            func menu(_ row: Int) -> NSMenu? {
                let rect = table.rect(ofRow: row)
                let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                let event = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: table.window?.windowNumber ?? 0, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: 1)!
                return table.menu(for: event)
            }
            let row = results.matches.firstIndex { $0.path == note }!
            let selected = table.selectedRow
            precondition(row != selected)
            let actions = menu(row)!
            let directoryMenu = menu(results.matches.firstIndex { $0.directory }!)!
            precondition(table.selectedRow == selected && app.current == current)
            precondition(
                actions.items.map(\.title) == [
                    "Reveal in Finder", "Reveal in File Tree", "Copy Path", "Open in Terminal",
                ])
            precondition(actions.items.allSatisfy { $0.image != nil })
            // A refresh can replace the entire result set while the menu is open.
            results.discard()
            directoryMenu.performActionForItem(at: directoryMenu.indexOfItem(withTitle: "Copy Path"))
            precondition(manager.clipboard.board.string(forType: .string) == vault.url(folder).path)
            actions.performActionForItem(at: actions.indexOfItem(withTitle: "Copy Path"))
            precondition(manager.clipboard.board.string(forType: .string) == vault.url(note).path)
            if results === app.quick.results { app.toggleSidebar() }
            actions.performActionForItem(at: actions.indexOfItem(withTitle: "Reveal in File Tree"))
            try wait(for: "reveal in the tree without opening the note") {
                self.app.nav.selectedEntries.map(\.path) == [note]
            }
            precondition(app.view.sidebarVisible && app.nav.treeFocused && app.current == current)
        }
    }

    private func testCreationSafety() throws {
        precondition(app.use(directory, blank: true) && !app.canUndo(redo: false))
        app.create(folder: true, in: "", proposed: "Protected")
        try Data().write(to: url("Protected/Child"))
        app.undo(redo: false)
        precondition(exists("Protected/Child") && !app.canUndo(redo: true))
        try files.removeItem(at: url("Protected/Child"))
        app.undo(redo: false)
        precondition(!exists("Protected") && app.canUndo(redo: true))
        try Data("new owner".utf8).write(to: url("Protected"))
        app.undo(redo: true)
        precondition((try? Data(contentsOf: url("Protected"))) == Data("new owner".utf8))
        app.create(in: "", proposed: "New")
        try wait(for: "the new file") { self.app.loaded && self.app.current == "New.md" }
        try files.moveItem(at: url("New.md"), to: url("Original.md"))
        try files.copyItem(at: url("Original.md"), to: url("New.md"))
        app.undo(redo: false)
        precondition(exists("Original.md") && exists("New.md") && !app.canUndo(redo: true))
        let other = manager.makeWorkspace()
        precondition(other.use(directory, blank: true) && !other.canUndo(redo: false))
        other.window.close()
    }
}
