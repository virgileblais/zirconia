import AppKit

/// Leave the target nil so AppKit sends the command to the key workspace window.
final class WorkspaceCommand: NSMenuItem {
    let available: (Workspace) -> Bool
    let run: (Workspace) -> Void

    init(_ title: String, key: String, available: @escaping (Workspace) -> Bool, run: @escaping (Workspace) -> Void) {
        self.available = available
        self.run = run
        super.init(title: title, action: #selector(WorkspaceWindow.performWorkspaceCommand(_:)), keyEquivalent: key)
    }
    required init(coder: NSCoder) { fatalError() }
}

extension NSMenu {
    fileprivate func command(
        _ title: String, _ icon: String? = nil, key: String = "", flags: NSEvent.ModifierFlags = .command,
        when available: @escaping (Workspace) -> Bool = { _ in true }, run: @escaping (Workspace) -> Void
    ) {
        let item = WorkspaceCommand(title, key: key, available: available, run: run)
        item.keyEquivalentModifierMask = flags
        if let icon { item.image = symbol(icon) }
        addItem(item)
    }
}

private final class FavoritesMenu: NSMenu, NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        guard let workspace = NSApp.keyWindow?.delegate as? Workspace, !workspace.nav.favorites.isEmpty else {
            addItem(withTitle: "No Favorites", action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        for path in workspace.nav.favorites {
            command(Entry(path: path).title) { $0.open(path) }
            items.last?.toolTip = path
        }
    }
}

extension Workspace {
    var canZoom: Bool { file != nil || preview?.kind == .image || preview?.kind == .model }

    func zoom(_ step: CGFloat) {
        if let image = window.firstResponder as? ImageViewport ?? preview?.content as? ImageViewport {
            image.zoom(step)
        } else if let model = window.firstResponder as? ModelCanvas ?? (preview?.content as? ModelView)?.canvas {
            if step == 0 {
                model.fit()
            } else {
                model.zoom(by: pow(1.25, Float(step)), at: NSPoint(x: model.bounds.midX, y: model.bounds.midY))
            }
        } else if file != nil {
            editor.zoom(step)
        }
    }

    static func installMenu() {
        let root = NSMenu()
        let app = root.branch("Zirconia")
        app.addItem(
            withTitle: "About Zirconia", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        app.separator()
        app.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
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

        let hasVault = { (w: Workspace) in w.vault != nil }
        let hasFile = { (w: Workspace) in w.file != nil }
        let markdown = { (w: Workspace) in w.file != nil && w.editor.markdown }
        let hasSelection = { (w: Workspace) in !w.current.isEmpty }
        let canTrash = { (w: Workspace) in w.trashSelection != nil }
        let file = root.branch("File")
        file.command("New Tab", "plus", key: "t", when: hasVault) { $0.window.newWindowForTab(nil) }
        file.command("New Note", "square.and.pencil", key: "n", when: hasVault) { $0.create() }
        file.command("New Folder", "folder.badge.plus", key: "n", flags: [.command, .shift], when: hasVault) {
            $0.create(folder: true)
        }
        let newWindow = file.addItem(
            withTitle: "New Window", action: #selector(AppDelegate.newWindow(_:)), keyEquivalent: "n")
        newWindow.keyEquivalentModifierMask = [.command, .option]
        newWindow.image = symbol("macwindow.badge.plus")
        file.separator()
        file.command("Open Folder…", "folder", key: "o") { $0.chooseFolder() }
        file.command("Open File…", "doc", key: "o", flags: [.command, .shift]) { $0.chooseFile() }
        file.command("Quick Open…", "magnifyingglass", key: "p", when: hasVault) { $0.quickOpen() }
        let favorites = FavoritesMenu(title: "Favorites")
        favorites.delegate = favorites
        let favoriteItem = file.addItem(withTitle: "Favorites", action: nil, keyEquivalent: "")
        favoriteItem.image = symbol("star")
        favoriteItem.submenu = favorites
        file.command("Show Folder in Finder", "folder", when: hasVault) {
            if let url = $0.vault?.root { NSWorkspace.shared.open(url) }
        }
        file.command("Refresh Index", "arrow.clockwise", when: hasVault) { $0.session?.events([], full: true) }
        file.separator()
        file.command("Rename", "pencil", key: "r", when: hasSelection) { $0.beginRename(Entry(path: $0.current)) }
        file.command("Toggle Favorite", "star", key: "d", when: hasSelection) { $0.favorite($0.current) }
        file.command("Move to Trash", "trash", when: canTrash) {
            if let item = $0.trashSelection { $0.trash(item) }
        }
        file.separator()
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = root.branch("Edit")
        let canUndo = { (w: Workspace) in w.activeUndoManager?.canUndo == true }
        let canRedo = { (w: Workspace) in w.activeUndoManager?.canRedo == true }
        edit.command("Undo", key: "z", when: canUndo) { $0.activeUndoManager?.undo() }
        edit.command("Redo", key: "z", flags: [.command, .shift], when: canRedo) {
            $0.activeUndoManager?.redo()
        }
        edit.separator()
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.separator()
        edit.command("Find in File…", "magnifyingglass", key: "f", when: hasFile) { $0.view.openFind() }
        edit.command(
            "Find and Replace…", "arrow.triangle.2.circlepath", key: "f", flags: [.command, .option], when: hasFile
        ) {
            $0.view.openFind(replace: true)
        }
        edit.command("Find Next", key: "g", when: hasFile) { $0.view.find.move(1) }
        edit.command("Find Previous", key: "g", flags: [.command, .shift], when: hasFile) { $0.view.find.move(-1) }
        edit.command("Search Folder…", "text.magnifyingglass", key: "f", flags: [.command, .shift], when: hasVault) {
            $0.searchVault()
        }

        edit.command(
            "Find and Replace in Folder…", "arrow.triangle.2.circlepath", key: "f", flags: [.command, .shift, .option],
            when: hasVault
        ) {
            $0.findInFolder()
        }

        let format = root.branch("Format")
        func action(
            _ title: String, _ icon: String, _ key: String = "", flags: NSEvent.ModifierFlags = .command,
            run: @escaping (SourceEditor) -> Void
        ) {
            format.command(title, icon, key: key, flags: flags, when: markdown) { run($0.editor) }
        }
        action("Bold", "bold", "b") { $0.wrap("**") }
        action("Italic", "italic", "i") { $0.wrap("*") }
        action("Strikethrough", "strikethrough", "x", flags: [.command, .shift]) { $0.wrap("~~") }
        action("Highlight", "highlighter", "h", flags: [.command, .shift]) { $0.highlight() }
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
        action("Insert Mermaid Diagram", "flowchart") { $0.insertDiagram() }
        format.separator()
        format.command("Insert Link…", "link", key: "k", when: markdown) { $0.insertLink() }
        format.command("Embed File…", "paperclip", key: "k", flags: [.command, .shift], when: markdown) {
            $0.insertLink(embed: true)
        }
        format.command("Import and Embed…", "square.and.arrow.down", when: markdown) { $0.importFiles() }
        format.command("Embed Website…", "globe", when: markdown) { $0.website() }
        format.separator()
        format.command("Copy Link to Selection", "link", key: "c", flags: [.command, .option], when: hasFile) {
            $0.editor.copyAnchor()
        }
        format.command("Copy Block Link", "text.quote", when: markdown) { $0.editor.copyBlockLink() }
        format.command("Follow Link", "arrow.up.right", key: "\r", when: markdown) { $0.editor.followCurrentLink() }

        let display = root.branch("View")
        let canToggle = { (w: Workspace) in markdown(w) || (w.loaded && w.current.supportsSourcePreview) }
        display.command("Toggle Live/Raw", "doc.plaintext", key: "e", flags: [.command, .shift], when: canToggle) {
            $0.toggleEditorMode()
        }
        display.command("Toggle Sidebar", "sidebar.left", key: "s", flags: [.command, .option]) { $0.toggleSidebar() }
        display.command(
            "Toggle Full Page Width", "arrow.left.and.right", key: "w", flags: [.control, .command], when: hasFile
        ) {
            $0.toggleWidth()
        }
        display.command("Toggle Formatting Bar", "textformat", key: "t", flags: [.command, .shift]) {
            $0.view.formatVisible.toggle()
            $0.prefs.set(!$0.view.formatVisible, forKey: "hideToolbar")
        }
        display.command("Customize Toolbar…", "slider.horizontal.3", when: markdown) {
            $0.view.formatVisible = true
            $0.prefs.set(false, forKey: "hideToolbar")
            $0.window.contentView?.layoutSubtreeIfNeeded()
            $0.view.toolbar.customize()
        }
        display.separator()
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        display.command("Toggle Section", "chevron.right", key: left, flags: [.command, .option], when: markdown) {
            $0.editor.foldCurrent()
        }
        display.command("Fold All Sections", key: left, flags: [.command, .option, .shift], when: markdown) {
            $0.editor.foldAll(true)
        }
        display.command("Unfold All Sections", key: right, flags: [.command, .option, .shift], when: markdown) {
            $0.editor.foldAll(false)
        }
        display.separator()
        display.command("Zoom In", key: "=", when: \.canZoom) { $0.zoom(1) }
        display.command("Zoom Out", key: "-", when: \.canZoom) { $0.zoom(-1) }
        display.command("Reset Zoom", key: "0", when: \.canZoom) { $0.zoom(0) }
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
        windows.addItem(
            withTitle: "Show Previous Tab", action: #selector(NSWindow.selectPreviousTab(_:)), keyEquivalent: "["
        )
        .keyEquivalentModifierMask = [.command, .shift]
        windows.addItem(withTitle: "Show Next Tab", action: #selector(NSWindow.selectNextTab(_:)), keyEquivalent: "]")
            .keyEquivalentModifierMask = [.command, .shift]
        windows.addItem(
            withTitle: "Move Tab to New Window", action: #selector(NSWindow.moveTabToNewWindow(_:)), keyEquivalent: "")
        windows.separator()
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.separator()
        windows.addItem(
            withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = root
    }
    private var activeUndoManager: UndoManager? {
        if let field = window.firstResponder as? NSTextView, field.isFieldEditor { return field.undoManager }
        return file == nil ? nil : editor.undo
    }
}
