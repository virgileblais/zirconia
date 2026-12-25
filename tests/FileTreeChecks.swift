import AppKit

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
        try testRangeSelection()
        try testMoves()
        try testClipboard()
        print("File tree checks passed")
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
}
