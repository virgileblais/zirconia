import AppKit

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
        check(
            command.keyEquivalent == "n" && command.keyEquivalentModifierMask == [.command, .option]
                && fileMenu.item(withTitle: "New Note…")?.keyEquivalentModifierMask == .command
                && fileMenu.item(withTitle: "New Folder…")?.keyEquivalentModifierMask == [.command, .shift],
            "New Window has a distinct keyboard shortcut")
        guard NSApp.sendAction(action, to: command.target, from: command),
            app.manager.workspaces.count == 2, let second = app.manager.workspaces.last, second !== app
        else {
            check(false, "Open a second workspace through File > New Window")
            finish()
            return
        }
        check(
            second.window !== app.window && second.window.isVisible && second.window.tabbingMode == .disallowed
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
        second.open("Attachments/Dispersion.svg")
        second.didLoad = {
            second.didLoad = nil
            self.check(
                second.current == self.app.current && second.view.forward.isEnabled && !self.app.view.forward.isEnabled,
                "Mouse navigation changes only the receiving window’s history")
            self.check(
                self.performCommand("Go", "Forward", in: second) && second.current == "Attachments/Dispersion.svg"
                    && self.app.current == "Created.md", "Go commands follow the window responder chain")
            self.testWindowClose(second)
        }
        clickMouseButton(3, in: second)
    }

    private func testWindowClose(_ second: Workspace) {
        guard let scratch = app.scratch, let vault = app.vault else {
            check(false, "Find test vault")
            finish()
            return
        }
        let empty = scratch.appendingPathComponent("Empty")
        check(
            second.use(empty) && second.vault !== vault && app.vault === vault && app.current == "Created.md",
            "Switch folders in one window without changing the other")
        second.window.performClose(nil)
        check(
            app.manager.workspaces.count == 1 && app.manager.workspaces.first === app && second.session == nil
                && app.window.isVisible, "Closing a window releases its session and leaves the other open")
        let paths = ["Research/Refraction.md", "Journal/Observations.md"]
        app.manager.open(paths.map { vault.url($0) } + [vault.url(paths[0])])
        let opened = app.manager.workspaces.filter { $0 !== app }
        check(
            opened.count == 2 && Set(opened.map(\.current)) == Set(paths) && opened.allSatisfy { $0.vault === vault }
                && app.current == "Created.md", "Finder opens every distinct file in its enclosing vault")
        for workspace in opened { workspace.window.performClose(nil) }
        finish()
    }
}
