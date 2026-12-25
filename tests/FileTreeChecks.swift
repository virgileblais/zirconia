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
}
