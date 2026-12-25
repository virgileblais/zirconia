import AppKit
import ZirconiaCore
import ZirconiaShared
import ZirconiaStorage

extension Verification {
    func testWindows() {
        app.didLoad = {
            self.app.didLoad = nil
            self.testNewWindow()
        }
        app.open("Created.md")
    }

    private func testNewWindow() {
        let editor = app.editor
        editor.replace(NSRange(location: editor.source.units, length: 0), with: "Original window")
        let selection = editor.source.ns.range(of: "Original window")
        editor.focus(selection)
        guard let fileMenu = NSApp.mainMenu?.item(withTitle: "File")?.submenu,
            let command = fileMenu.item(withTitle: "New Window"), let action = command.action
        else {
            check(false, "Find File > New Window")
            finish()
            return
        }
        fileMenu.update()
        check(
            command.isEnabled && command.keyEquivalent == "n"
                && command.keyEquivalentModifierMask == [.command, .option]
                && fileMenu.item(withTitle: "New Note")?.keyEquivalentModifierMask == .command
                && fileMenu.item(withTitle: "New Folder")?.keyEquivalentModifierMask == [.command, .shift],
            "New Window has a distinct keyboard shortcut")
        guard NSApp.sendAction(action, to: command.target, from: command),
            app.manager.workspaces.count == 2, let second = app.manager.workspaces.last, second !== app
        else {
            check(false, "Open a second workspace through File > New Window")
            finish()
            return
        }
        check(
            second.window !== app.window && second.window.isVisible && second.window.tabGroup !== app.window.tabGroup
                && second.editor !== editor && second.session === app.session,
            "Separate native windows share the vault session")
        second.didLoad = {
            second.didLoad = nil
            self.check(
                !self.app.edited && second.current == self.app.current && second.editor.source == editor.source
                    && second.editor.sourceSelection == selection && !second.view.back.isEnabled,
                "New Window saves pending edits and restores the selection with fresh history")
            self.testWindowCommands(second)
        }
    }

    private func testWindowCommands(_ second: Workspace) {
        let original = app.editor.source
        check(
            performCommand("Format", "Bold", in: second) && second.editor.source.contains("**Original window**")
                && app.editor.source == original,
            "Formatting changes only the receiving window")
        check(
            performCommand("Edit", "Undo", in: second) && second.editor.source == original
                && app.editor.source == original, "Undo is scoped to the second editor")
        let sidebar = app.view.sidebarVisible
        check(
            performCommand("View", "Toggle Sidebar", in: second) && second.view.sidebarVisible != sidebar
                && app.view.sidebarVisible == sidebar, "Each window has an independent layout")
        let favorite = app.nav.favorites.contains(app.current)
        second.nav.icons[second.current] = FileIcon(symbol: "moon", color: "blue")
        check(
            performCommand("File", "Toggle Favorite", in: second) && app.nav.favorites.contains(app.current) != favorite
                && app.nav.icons[app.current]?.symbol == "moon", "Synchronize favorites and icons between windows")
        let range = app.editor.sourceSelection
        second.editor.replace(NSRange(location: original.units, length: 0), with: "\nSaved in another window.")
        app.didLoad = {
            self.app.didLoad = nil
            self.check(
                self.app.editor.source == second.editor.source && self.app.editor.sourceSelection == range,
                "A clean window reloads a sibling’s save without losing its selection")
            self.testConcurrentEdits(second)
        }
        let commands = NSApp.mainMenu?.item(withTitle: "File")?.submenu?.items ?? []
        check(
            !commands.contains { $0.title.hasPrefix("Save") || $0.keyEquivalent == "s" },
            "Write sibling edits automatically without any File menu save command")
    }

    private func testConcurrentEdits(_ second: Workspace) {
        let end = NSRange(location: app.editor.source.units, length: 0)
        app.editor.replace(end, with: " First change.")
        second.editor.replace(end, with: " Conflicting change.")
        let reply = app.manager.requestQuit { _ in self.check(false, "Unexpected deferred quit") }
        guard reply == .terminateCancel, let note = app.file?.url else {
            check(false, "A conflicting edit cancels quit")
            finish()
            return
        }
        second.window.performClose(nil)
        let disk = try? String(contentsOf: note, encoding: .utf8)
        check(
            app.manager.workspaces.count == 2 && app.session != nil && app.session === second.session
                && disk == app.editor.source && second.edited && second.editor.source.hasSuffix("Conflicting change."),
            "Conflicting edits cancel quit and close without overwriting either version")
        // Exercise the same reload path as the conflict dialog's Reload from Disk button.
        second.didLoad = {
            second.didLoad = nil
            self.check(
                second.editor.source == self.app.editor.source, "Both windows remain usable after cancelling quit")
            self.testWindowHistory(second)
        }
        second.open(second.current, record: false, force: true)
    }

    private func testWindowHistory(_ second: Workspace) {
        second.open("Attachments/Dispersion.svg")
        second.didLoad = {
            second.didLoad = nil
            self.check(
                second.current == self.app.current && second.view.forward.isEnabled && !self.app.view.forward.isEnabled,
                "Mouse navigation changes only the receiving window’s history")
            self.check(
                self.performCommand("Go", "Forward", in: second) && second.current == "Attachments/Dispersion.svg"
                    && self.app.current == "Created.md", "Go commands follow the window responder chain")
            self.testWindowRename(second)
        }
        clickMouseButton(3, in: second)
    }

    private func testWindowRename(_ second: Workspace) {
        let destination = "Journal/Moved.md"
        app.editor.replace(NSRange(location: app.editor.source.units, length: 0), with: " Before moving.")
        app.didLoad = {
            self.app.didLoad = nil
            self.check(
                self.app.current == destination && self.app.editor.source.hasSuffix("Before moving.")
                    && self.app.nav.icons[destination]?.symbol == "moon" && second.nav.icons["Created.md"] == nil,
                "Moving a file saves the other window’s edits and updates both sidebars")
            second.didLoad = {
                second.didLoad = nil
                self.check(second.current == destination, "The second window’s history follows the move")
                self.testWindowClose(second)
            }
            self.clickMouseButton(3, in: second)
        }
        second.relocate(Entry(path: app.current), to: destination)
    }

    private func testWindowClose(_ second: Workspace) {
        guard let scratch = app.scratch, let vault = app.vault else {
            check(false, "Find test vault")
            finish()
            return
        }
        let empty = scratch.appendingPathComponent("Empty")
        let original = app.current
        check(
            second.use(empty) && second.vault !== vault && app.vault === vault && app.current == original,
            "Switch folders in one window without changing the other")
        second.window.performClose(nil)
        check(
            app.manager.workspaces.count == 1 && app.manager.workspaces.first === app && second.session == nil
                && app.window.isVisible, "Closing a window releases its session and leaves the other open")
        check(
            app.manager.newWindow(from: app, path: "No such note.md") == nil && app.manager.workspaces.count == 1,
            "A missing sidebar entry never opens an empty window")
        let folder = URL(fileURLWithPath: vault.url("Research").path, isDirectory: false)
        app.manager.open([folder])
        let folderWindow = app.manager.workspaces.last
        check(
            folderWindow?.vault?.root.path == folder.path && app.vault === vault,
            "A Finder folder opens as a separate vault even without a trailing slash")
        if folderWindow !== app { folderWindow?.window.performClose(nil) }
        let paths = ["Research/Refraction.md", "Journal/Observations.md"]
        app.manager.open(paths.map { vault.url($0) } + [vault.url(paths[0])])
        let opened = app.manager.workspaces.filter { $0 !== app }
        check(
            opened.count == 2 && Set(opened.map(\.current)) == Set(paths) && opened.allSatisfy { $0.vault === vault }
                && app.current == original, "Finder opens every distinct file in its enclosing vault")
        for workspace in opened { workspace.window.performClose(nil) }
        testDockMenu()
        testImportQuit()
    }

    private func testDockMenu() {
        guard let delegate = NSApp.delegate as? AppDelegate, let menu = delegate.applicationDockMenu(NSApp),
            let window = menu.item(withTitle: "New Window"), let note = menu.item(withTitle: "New Note")
        else {
            check(false, "Offer New Window and New Note in the Dock")
            return
        }
        let original = app.current
        menu.performActionForItem(at: menu.index(of: window))
        guard let other = app.manager.workspaces.last, other !== app else {
            check(false, "Open a separate window from the Dock")
            return
        }
        defer { other.window.performClose(nil) }
        check(other.current == original && other.session === app.session, "Duplicate the front workspace from the Dock")
        menu.performActionForItem(at: menu.index(of: note))
        check(
            app.current == original && other.current != original && other.current.parentPath == original.parentPath
                && other.fileURL(other.current, notify: false) != nil,
            "Create a note from the Dock in the most recent window without a key window")
    }

    private func testImportQuit() {
        let path = "Journal/Observations.md"
        app.editor.replace(NSRange(location: app.editor.source.units, length: 0), with: " Still editing.")
        let menu = app.fileMenu([Entry(path: path)])
        let index = menu.indexOfItem(withTitle: "Open in New Window")
        if index >= 0 { menu.performActionForItem(at: index) }
        guard let other = app.manager.workspaces.last, other !== app, other.current == path,
            let first = app.file?.url, let vault = app.vault
        else {
            check(false, "Open a sidebar file in its own window")
            finish()
            return
        }
        check(
            app.edited && app.editor.source.hasSuffix("Still editing."),
            "Opening a different file in a new window leaves unrelated edits alone")
        other.didLoad = {
            other.didLoad = nil
            let attachment = IncomingAttachment.file(vault.url("Attachments/Test.stl"))
            self.app.attach([attachment])
            other.attach([attachment])
            other.window.performClose(nil)
            self.check(
                other.window.isVisible && other.pendingFileOperations == 1 && self.app.pendingFileOperations == 1,
                "A close request waits for the window’s pending attachment")
            let reply = self.app.manager.requestQuit { allowed in
                let files = [first, vault.url(path)]
                let saved = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
                self.check(
                    allowed && saved.count == 2 && saved.allSatisfy { $0.contains("![[/Attachments/Test.stl]]") }
                        && self.app.manager.workspaces.isEmpty,
                    "Quit waits for both imports, saves both notes and releases all workspaces")
                self.finish()
            }
            self.check(reply == .terminateLater, "Defer termination while any window is importing")
        }
    }
}
