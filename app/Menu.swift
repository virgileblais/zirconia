import AppKit

extension Workspace {
    func installMenu() {
        let root = NSMenu()
        let app = root.branch("Zirconia")
        app.addItem(
            withTitle: "About Zirconia", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        app.separator()
        let services = app.branch("Services")
        NSApp.servicesMenu = services
        app.separator()
        app.addItem(withTitle: "Hide Zirconia", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(
            withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h"
        ).keyEquivalentModifierMask = [.command, .option]
        app.addItem(
            withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.separator()
        app.addItem(withTitle: "Quit Zirconia", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = root.branch("File")
        file.entry("New Note…", "square.and.pencil", key: "n") { [weak self] in self?.create() }
        file.entry("New Folder…", "folder.badge.plus", key: "n", flags: [.command, .shift]) { [weak self] in
            self?.create(folder: true)
        }
        file.separator()
        file.entry("Open Folder…", "folder", key: "o") { [weak self] in self?.chooseFolder() }
        file.entry("Open File…", "doc", key: "o", flags: [.command, .shift]) { [weak self] in self?.chooseFile() }
        file.entry("Quick Open…", "magnifyingglass", key: "p") { [weak self] in self?.quickOpen() }
        file.separator()
        file.entry("Save", key: "s") { [weak self] in _ = self?.flush() }
        file.entry("Save a Copy…", key: "s", flags: [.command, .shift]) { [weak self] in _ = self?.saveCopy() }
        file.entry("Toggle Favorite", "star", key: "d") { [weak self] in if let self { self.favorite(self.current) } }
        file.separator()
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = root.branch("Edit")
        edit.entry("Undo", key: "z") { [weak self] in self?.performUndo(false) }
        edit.entry("Redo", key: "z", flags: [.command, .shift]) { [weak self] in self?.performUndo(true) }
        edit.separator()
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.separator()
        edit.entry("Find in File…", "magnifyingglass", key: "f") { [weak self] in self?.view.openFind() }
        edit.entry("Find Next", key: "g") { [weak self] in self?.view.find.move(1) }
        edit.entry("Find Previous", key: "g", flags: [.command, .shift]) { [weak self] in self?.view.find.move(-1) }
        edit.entry("Search Vault…", "text.magnifyingglass", key: "f", flags: [.command, .shift]) { [weak self] in
            self?.searchVault()
        }

        let format = root.branch("Format")
        func action(
            _ title: String, _ icon: String, _ key: String = "", flags: NSEvent.ModifierFlags = .command,
            run: @escaping (SourceEditor) -> Void
        ) {
            format.entry(title, icon, key: key, flags: flags) { [weak self] in
                guard let self, self.file != nil, self.editor.markdown else { return }
                run(self.editor)
            }
        }
        action("Bold", "bold", "b") { $0.wrap("**") }
        action("Italic", "italic", "i") { $0.wrap("*") }
        action("Strikethrough", "strikethrough", "x", flags: [.command, .shift]) { $0.wrap("~~") }
        action("Highlight", "highlighter", "h", flags: [.command, .shift]) { $0.wrap("==") }
        action("Inline Code", "chevron.left.forwardslash.chevron.right", "e") { $0.wrap("`") }
        action("Superscript", "textformat.superscript") { $0.wrap("^") }
        action("Subscript", "textformat.subscript") { $0.wrap("~") }
        format.separator()
        for n in 1...6 {
            action("Heading \(n)", "textformat", String(n)) { $0.prefix(String(repeating: "#", count: n) + " ") }
        }
        action("Paragraph", "text.alignleft", "0", flags: [.command, .option]) { $0.prefix("") }
        format.separator()
        action("Task List", "checklist", "l", flags: [.command, .shift]) { $0.prefix("- [ ] ") }
        action("Insert Table", "tablecells", "t", flags: [.command, .option]) { $0.insertTable() }
        action("Insert Callout…", "text.quote") { $0.insertCallout() }
        action("Add Property…", "plus") { $0.changeProperty() }

        let links = root.branch("Links")
        links.entry("Insert Link…", "link", key: "k") { [weak self] in self?.insertLink() }
        links.entry("Embed from Vault…", "paperclip", key: "k", flags: [.command, .shift]) { [weak self] in
            self?.insertLink(embed: true)
        }
        links.entry("Import and Embed…", "square.and.arrow.down") { [weak self] in self?.importFiles() }
        links.entry("Embed Website…", "globe") { [weak self] in
            if self?.file != nil && self?.editor.markdown == true { self?.website() }
        }
        links.separator()
        links.entry("Copy Link to Selection", "link", key: "c", flags: [.command, .option]) { [weak self] in
            self?.editor.copyAnchor()
        }
        links.entry("Copy Block Link", "text.quote") { [weak self] in
            if self?.editor.markdown == true { self?.editor.copyBlockLink() }
        }
        links.entry("Follow Link", "arrow.up.right", key: "\r") { [weak self] in self?.editor.followCurrentLink() }

        let display = root.branch("View")
        display.entry("Toggle Source View", "doc.plaintext", key: "e", flags: [.command, .shift]) { [weak self] in
            self?.toggleEditorMode()
        }
        display.entry("Toggle Sidebar", "sidebar.left", key: "s", flags: [.command, .option]) { [weak self] in
            self?.toggleSidebar()
        }
        display.entry("Toggle Inspector", "sidebar.right", key: "i", flags: [.command, .option]) { [weak self] in
            self?.toggleInspector()
        }
        display.entry("Toggle Formatting Bar", "textformat", key: "t", flags: [.command, .shift]) { [weak self] in
            guard let self else { return }
            self.view.formatVisible.toggle()
            self.prefs.set(!self.view.formatVisible, forKey: "hideToolbar")
        }
        display.separator()
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        display.entry("Toggle Section", "chevron.right", key: left, flags: [.command, .option]) { [weak self] in
            self?.editor.foldCurrent()
        }
        display.entry("Fold All Sections", key: left, flags: [.command, .option, .shift]) { [weak self] in
            self?.editor.foldAll(true)
        }
        display.entry("Unfold All Sections", key: right, flags: [.command, .option, .shift]) { [weak self] in
            self?.editor.foldAll(false)
        }
        display.separator()
        display.entry("Larger Text", key: "=") { [weak self] in self?.editor.zoom(1) }
        display.entry("Smaller Text", key: "-") { [weak self] in self?.editor.zoom(-1) }
        display.entry("Actual Size", key: "0") { [weak self] in self?.editor.zoom(0) }
        display.separator()
        display.addItem(
            withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"
        ).keyEquivalentModifierMask = [.control, .command]

        let history = root.branch("Go")
        history.addItem(
            withTitle: "Back", action: #selector(WorkspaceWindow.goBackInVault(_:)), keyEquivalent: "["
        ).image = symbol("chevron.left")
        history.addItem(
            withTitle: "Forward", action: #selector(WorkspaceWindow.goForwardInVault(_:)), keyEquivalent: "]"
        ).image = symbol("chevron.right")
        let windows = root.branch("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        let help = root.branch("Help")
        help.entry("Using Zirconia", "questionmark.circle") { [weak self] in
            guard let self else { return }
            self.openStarter()
            if self.vault?.root.path == self.starter.resolvingSymlinksInPath().path { self.open("Using Zirconia.md") }
        }
        NSApp.helpMenu = help
        NSApp.mainMenu = root
    }
    private func performUndo(_ redo: Bool) {
        let manager: UndoManager?
        if let field = window.firstResponder as? NSTextView, field.isFieldEditor {
            manager = field.undoManager
        } else {
            manager = editor.undo
        }
        if redo { manager?.redo() } else { manager?.undo() }
    }
}
