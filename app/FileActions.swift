import AppKit

extension Workspace {
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder of notes and files. Zirconia opens it in place."
        panel.prompt = "Open Folder"
        if panel.runModal() == .OK, let url = panel.url { _ = use(url) }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.directoryURL = vault?.root
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url { openURL(url) }
    }

    func foldersMenu() -> NSMenu {
        let menu = NSMenu()
        menu.entry("Open Folder…", "folder", key: "o") { [weak self] in self?.chooseFolder() }
        menu.entry("Open File…", "doc") { [weak self] in self?.chooseFile() }
        if !nav.favorites.isEmpty {
            menu.separator()
            let branch = menu.branch("Favorites", "star")
            for file in nav.favorites {
                branch.entry(Entry(path: file).title) { [weak self] in self?.open(file) }
            }
        }
        menu.separator()
        menu.entry("Find and Replace in Folder…", "arrow.triangle.2.circlepath") { [weak self] in self?.findInFolder() }
        menu.entry("Show Folder in Finder", "folder") { [weak self] in
            if let url = self?.vault?.root { NSWorkspace.shared.open(url) }
        }
        menu.entry("Refresh Index", "arrow.clockwise") { [weak self] in self?.session?.events([], full: true) }
        return menu
    }

    @discardableResult func fileMenu(_ item: Entry?, into menu: NSMenu = NSMenu()) -> NSMenu {
        let parent = item?.directory == true ? item!.path : item?.path.parentPath ?? ""
        menu.entry("New Note", "square.and.pencil") { [weak self] in self?.create(in: parent) }
        menu.entry("New Folder", "folder.badge.plus") { [weak self] in self?.create(folder: true, in: parent) }
        guard let item, !item.path.isEmpty else { return menu }
        menu.separator()
        if !item.directory {
            menu.entry("Open in New Tab", "plus.square.on.square") { [weak self] in
                if let self { self.manager.newTab(from: self, path: item.path) }
            }
            menu.entry("Open in New Window", "macwindow.badge.plus") { [weak self] in
                if let self { self.manager.newWindow(from: self, path: item.path) }
            }
            let pinned = nav.favorites.contains(item.path)
            menu.entry(pinned ? "Remove from Favorites" : "Add to Favorites", pinned ? "star.slash" : "star") {
                [weak self] in self?.favorite(item.path)
            }
            menu.entry("Copy File Link", "link") { [weak self] in
                copyString("[[/\(item.path.wikiComponent)]]")
                self?.view.notice("File link copied")
            }
            if file != nil && editor.markdown && item.path != current {
                menu.entry("Embed in Current Note", "paperclip") { [weak self] in
                    self?.editor.insertBlock("![[/\(item.path.wikiComponent)]]")
                }
            }
        }
        if item.directory {
            menu.entry("Find and Replace in Folder…", "arrow.triangle.2.circlepath") { [weak self] in
                self?.findInFolder(item.path)
            }
        }
        menu.entry("Change Icon…", "paintpalette") { [weak self] in self?.customIcon(item) }
        menu.entry("Rename", "pencil") { [weak self] in self?.beginRename(item) }
        menu.entry("Move…", "folder") { [weak self] in self?.move(item) }
        menu.entry("Show in Finder", "arrow.up.right.square") { [weak self] in
            if let url = self?.vault?.url(item.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        menu.separator()
        menu.entry("Move to Trash…", "trash") { [weak self] in self?.trash(item) }
        return menu
    }

    // Favorites and icons belong to the vault. Never write a window's old copy
    // over them when saving layout or closing a window.
    private func saveFileSettings() {
        guard let session else { return }
        prefs.set(nav.favorites, forKey: key + "favorites")
        prefs.set(try? JSONEncoder().encode(nav.icons), forKey: key + "icons")
        for workspace in session.workspaces {
            if workspace.nav.favorites != nav.favorites { workspace.nav.favorites = nav.favorites }
            if workspace.nav.icons != nav.icons {
                workspace.nav.icons = nav.icons
                workspace.nav.select(workspace.current, reveal: false)
            }
        }
    }
    func favorite(_ path: String) {
        guard !path.isEmpty else { return }
        if nav.favorites.contains(path) {
            nav.favorites.removeAll { $0 == path }
        } else {
            nav.favorites.insert(path, at: 0)
        }
        saveFileSettings()
    }
    func iconPicker(for item: Entry) -> IconPicker {
        IconPicker(item: item, icon: nav.icons[item.path]) { [weak self, weak vault] spec in
            guard let self, let vault, self.vault === vault else { return }
            self.nav.icons[item.path] = spec
            self.saveFileSettings()
        }
    }
    func customIcon(_ item: Entry) {
        iconPopover?.close()
        let picker = iconPicker(for: item)
        let popover = NSPopover()
        iconPopover = popover
        popover.behavior = .semitransient
        popover.contentViewController = picker
        popover.contentSize = picker.view.frame.size
        picker.close = { [weak popover] in popover?.performClose(nil) }
        if view.sidebarVisible, let rect = nav.anchor(for: item.path) {
            popover.show(relativeTo: rect, of: nav, preferredEdge: .maxX)
        } else {
            let anchor = NSRect(x: max(0, view.bounds.maxX - 48), y: 0, width: 34, height: 1)
            popover.show(relativeTo: anchor, of: view, preferredEdge: .minY)
        }
        popover.contentViewController?.view.window?.makeFirstResponder(picker.search)
    }

    private func valid(_ name: String) -> Bool {
        if name.isEmpty || name.hasPrefix(".") || name.contains("/") || name.contains(":")
            || name.rangeOfCharacter(from: .controlCharacters) != nil
        {
            view.notice("Choose a visible file name without slashes or colons.")
            return false
        }
        return true
    }
    func create(folder: Bool = false, in parent: String? = nil, proposed: String? = nil) {
        guard let vault, flush() else { return }
        let directory = parent ?? nav.selectedFolder
        let parentURL = vault.url(directory)
        let title = proposed?.trimmed
        if let title, !valid(title) { return }
        // Without-overwriting creation also covers another tab or a sync
        // provider claiming the next untitled name between two attempts.
        var number = 1
        while true {
            var name = title ?? "untitled-\(number)"
            if !folder && name.ext.isEmpty { name += ".md" }
            let url = parentURL.appendingPathComponent(name)
            guard let path = vault.relative(url), path.parentPath == directory else { return }
            do {
                if folder {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                } else {
                    let content =
                        FileKind(name) == .markdown
                        ? (title == nil ? "# " : "# \(name.ns.deletingPathExtension)\n\n") : ""
                    try Data(content.utf8).write(to: url, options: .withoutOverwriting)
                }
                session?.events([path])
                if !folder {
                    open(path, placeCaretAtEnd: true)
                } else if title == nil {
                    beginRename(Entry(path: path, directory: true))
                }
                return
            } catch CocoaError.fileWriteFileExists where title == nil {
                number += 1
            } catch {
                show(error)
                return
            }
        }
    }

    func beginRename(_ item: Entry) {
        if !view.sidebarVisible { toggleSidebar() }
        view.layoutSubtreeIfNeeded()
        nav.beginRename(item)
    }

    func rename(_ item: Entry, to name: String) {
        var name = name.trimmed
        guard valid(name) else { return }
        if !item.directory && name.ext.isEmpty && !item.name.ext.isEmpty {
            name += "." + item.name.ns.pathExtension
        }
        let path = item.path.parentPath.ns.appendingPathComponent(name)
        relocate(item, to: path)
    }

    private func move(_ item: Entry) {
        guard let vault else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = vault.root
        panel.message = "Choose a destination inside this folder. Existing links keep their original targets."
        panel.prompt = "Move Here"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        guard let path = vault.relative(dir.appendingPathComponent(item.name)) else {
            view.notice("Choose a destination inside the open folder.")
            return
        }
        relocate(item, to: path)
    }
    private func saveAffectedEditors(_ item: Entry) -> Bool {
        guard let session else { return false }
        return session.workspaces.allSatisfy { workspace in
            !item.contains(workspace.current) || workspace.flush(updateName: false)
        }
    }

    private func updatePaths(_ transform: (String) -> String?) {
        nav.favorites = nav.favorites.compactMap(transform)
        nav.icons = Dictionary(
            nav.icons.compactMap { path, icon in transform(path).map { ($0, icon) } },
            uniquingKeysWith: { _, second in second })
        saveFileSettings()
        for workspace in session?.workspaces ?? [] {
            workspace.nav.updateExpandedPaths(transform)
            workspace.updateHistoryPaths(transform)
        }
        if let last = prefs.string(forKey: key + "file") { prefs.set(transform(last), forKey: key + "file") }
    }

    @discardableResult func relocate(_ item: Entry, to path: String, matching expected: OpenFile? = nil) -> Bool {
        guard let vault, !item.path.isEmpty, path != item.path else { return false }
        guard !item.contains(path.parentPath), vault.relative(vault.url(item.path)) == item.path,
            vault.validDestination(path, from: item.path)
        else {
            view.notice("Invalid destination")
            return false
        }
        guard saveAffectedEditors(item) else { return false }
        do {
            try coordinatedMove(from: vault.url(item.path), to: vault.url(path), matching: expected)
            updatePaths { value in
                item.contains(value) ? path + value.dropFirst(item.path.count) : value
            }
            session?.events([item.path, path])
            return true
        } catch StorageIssue.conflict {
            view.notice("The note changed on disk. Its name was left unchanged.")
            checkExternalChange()
            return false
        } catch CocoaError.fileWriteFileExists {
            view.notice("“\(Entry(path: path).name)” already exists in that folder.")
            return false
        } catch {
            show(error)
            return false
        }
    }
    func trash(_ item: Entry) {
        guard let vault, window.attachedSheet == nil else { return }
        guard let target = TrashTarget(item, in: vault) else {
            view.notice("This item has moved or is no longer available.")
            return
        }
        let sheet = NSAlert()
        sheet.alertStyle = .warning
        sheet.messageText = "Move “\(item.name)” to the Trash?"
        sheet.informativeText =
            item.directory
            ? "This will move the folder and everything inside it to the Trash."
            : "This will move the file to the Trash and close it in all Zirconia tabs."
        let move = sheet.addButton(withTitle: "Move to Trash")
        move.hasDestructiveAction = true
        move.keyEquivalent = ""
        let cancel = sheet.addButton(withTitle: "Cancel")
        sheet.window.defaultButtonCell = cancel.cell as? NSButtonCell
        sheet.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, self.vault === vault else { return }
            guard TrashTarget(item, in: vault) == target else {
                self.view.notice("The item changed while the dialog was open. Nothing was deleted.")
                return
            }
            guard self.saveAffectedEditors(item), TrashTarget(item, in: vault) != nil else { return }
            do {
                try FileManager.default.trashItem(at: target.url, resultingItemURL: nil)
                self.updatePaths { item.contains($0) ? nil : $0 }
                self.session?.events([item.path])
            } catch { self.show(error) }
        }
    }

    func quickOpen() {
        guard let vault else { return }
        quick.show(in: window, vault: vault, prompt: "Find a file…") { [weak self] name in self?.open(name) }
    }
    func insertLink(embed: Bool = false, range: NSRange? = nil) {
        guard file != nil, editor.markdown, let vault else { return }
        let r = range ?? editor.sourceSelection
        let alias = range == nil ? editor.source.slice(r).trimmed : ""
        let original = current
        quick.show(
            in: window, vault: vault,
            prompt: embed ? "Choose a file or enter a URL…" : "Choose a file, URL or note#heading…",
            allowTarget: true
        ) { [weak self] target in
            guard let self, self.current == original else { return }
            let media = MediaTarget(target)
            let name = vault.resolve(target, from: original)
            let dest =
                name.map { "/" + $0.wikiComponent + (media.fragment.isEmpty ? "" : "#" + media.fragment.wikiComponent) }
                ?? target
            if embed {
                self.editor.insertBlock("![[\(dest)]]")
            } else if media.isRemote {
                let label = alias.isEmpty ? URL(string: target)?.host ?? target : alias
                self.editor.replace(r, with: "[\(label)](\(target))")
            } else {
                let text = alias.isEmpty ? name.map { Entry(path: $0).title } ?? "" : alias
                let canAlias =
                    !text.isEmpty && text.rangeOfCharacter(from: CharacterSet(charactersIn: "[]|\n\r")) == nil
                self.editor.replace(r, with: "[[\(dest)\(canAlias ? "|" + text : "")]]")
            }
        }
    }
    func website() {
        guard
            let input = prompt(
                "Embed website", fields: [PromptField("URL", hint: "https://example.com")], accept: "Insert")
        else { return }
        let target = input[0].trimmed
        guard MediaTarget(target).isRemote, URL(string: target)?.host != nil else {
            view.notice("Enter an HTTP or HTTPS address.")
            return
        }
        editor.insertBlock("![[\(target)|680x380]]")
    }
    func importFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Embed"
        panel.message = "Files outside this folder are copied into its Attachments folder."
        if panel.runModal() == .OK { attach(panel.urls.map(IncomingAttachment.file)) }
    }
    func attach(_ items: [IncomingAttachment]) {
        guard let vault, let file, editor.markdown, !items.isEmpty else { return }
        let id = editor.markAttachmentPosition()
        pendingFileOperations += 1
        view.notice("Preparing \(items.count) attachment\(items.count == 1 ? "" : "s")…")
        attachments.async { [weak self] in
            let results = items.map { item in Result { try AttachmentStore.store(item, into: vault) } }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.finishFileOperation() }
                let paths = results.compactMap { try? $0.get() }
                if self.vault === vault && !paths.isEmpty { self.session?.events(paths) }
                if self.file === file {
                    self.editor.insertAttachments(paths, at: id)
                    if !paths.isEmpty {
                        self.view.notice(
                            paths.count == 1 ? "Attachment inserted" : "\(paths.count) attachments inserted")
                    }
                } else if !paths.isEmpty {
                    self.view.notice("Files ready in \(vault.root.lastPathComponent). Use ⇧⌘K to insert them.")
                }
                if let issue = results.compactMap({ result -> Error? in
                    if case .failure(let error) = result { return error }
                    return nil
                }).first {
                    self.show(issue)
                }
            }
        }
    }
    func toggleSidebar() {
        view.sidebarVisible.toggle()
        prefs.set(!view.sidebarVisible, forKey: "hideSidebar")
    }
    func searchVault(_ query: String? = nil) {
        if !view.sidebarVisible { toggleSidebar() }
        view.layoutSubtreeIfNeeded()
        nav.beginSearch(query)
    }
}

extension Entry {
    func contains(_ other: String) -> Bool { other == path || other.hasPrefix(path + "/") }
}
