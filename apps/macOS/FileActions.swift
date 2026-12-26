import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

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

    func fileMenu(_ items: [Entry]) -> NSMenu {
        let menu = NSMenu()
        if items.count > 1 {
            addSelectionCommands(items, to: menu)
            return menu
        }
        let item = items.first
        let parent = item?.directory == true ? item!.path : item?.path.parentPath ?? ""
        menu.entry("New Note", "square.and.pencil") { [weak self] in self?.create(in: parent) }
        menu.entry("New Folder", "folder.badge.plus") { [weak self] in self?.create(folder: true, in: parent) }
        if canPasteFiles {
            menu.entry("Paste", "doc.on.clipboard") { [weak self] in self?.pasteFiles(in: parent) }
        }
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
        addSelectionCommands(items, to: menu)
        return menu
    }

    private func addSelectionCommands(_ items: [Entry], to menu: NSMenu) {
        menu.entry("Cut", "scissors") { [weak self] in self?.copyFiles(items, cut: true) }
        menu.entry("Copy", "doc.on.doc") { [weak self] in self?.copyFiles(items, cut: false) }
        menu.entry("Move…", "folder") { [weak self] in self?.move(items) }
        menu.entry("Show in Finder", "arrow.up.right.square") { [weak self] in
            guard let vault = self?.vault else { return }
            NSWorkspace.shared.activateFileViewerSelecting(items.map { vault.url($0.path) })
        }
        menu.separator()
        menu.entry("Move to Trash", "trash") { [weak self] in self?.trash(items) }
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
                let item = Entry(path: path, directory: folder)
                let content =
                    FileKind(name) == .markdown
                    ? (title == nil ? "# " : "# \(name.ns.deletingPathExtension)\n\n") : ""
                try writeCreation(item, contents: folder ? nil : Data(content.utf8), redo: false)
                if folder && title == nil { beginRename(item) }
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
        guard relocate(item, to: path), !item.directory, FileKind(item.name) == .markdown,
            FileKind(name) == .markdown, let vault, let session
        else { return }
        let untitled = #"(?i)^untitled(?:-\d+)?$"#
        let stem = name.ns.deletingPathExtension
        guard item.name.ns.deletingPathExtension.range(of: untitled, options: .regularExpression) != nil,
            stem.range(of: untitled, options: .regularExpression) == nil
        else { return }
        let title = stem.split { $0.isWhitespace || $0 == "-" || $0 == "_" }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        guard !title.isEmpty else { return }

        // A tree rename can target a closed note, or one whose first read is
        // still in flight. Use the live editor when possible to preserve undo.
        do {
            let open = session.workspaces.filter { $0.current == path }
            if let workspace = open.first(where: { $0.loaded && $0.editor.markdown && $0.file != nil }) {
                if let patch = try initialHeading(title, in: workspace.editor.source) {
                    workspace.insertInitialHeading(patch)
                }
            } else {
                let file = try OpenFile(url: vault.url(path), localOnly: true)
                let source = file.decoded.content
                guard file.canRoundTrip, let patch = try initialHeading(title, in: source) else { return }
                try file.save(source.replacing(patch.range, with: patch.text))
                for workspace in session.workspaces { workspace.creations.saved(path, in: vault) }
                for workspace in open where !workspace.loaded { workspace.open(path, record: false, force: true) }
                session.events([path])
            }
        } catch {
            view.notice("The file was renamed, but its title could not be added. \(error.localizedDescription)")
        }
    }

    private func initialHeading(_ title: String, in source: String) throws -> TextPatch? {
        let model = try Markdown.parse(source)
        guard model.title == nil, !model.headings.contains(where: { $0.level == 1 && !$0.title.trimmed.isEmpty })
        else { return nil }
        let start = model.blocks.first(where: { $0.kind == "meta" })?.end ?? 0
        var end = start
        source.ns.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        let first = NSRange(location: start, length: end - start)
        if source.slice(first).trimmed == "#" { return TextPatch(first, "# \(title)") }
        let newline = start > 0 && start == source.units && !source.hasSuffix("\n") ? "\n" : ""
        return TextPatch(NSRange(location: start, length: 0), newline + "# \(title)\n\n")
    }

    private func move(_ items: [Entry]) {
        guard let vault else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = vault.root
        panel.message = "Choose a destination inside this folder. Existing links keep their original targets."
        panel.prompt = "Move Here"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let folder =
            dir.standardizedFileURL.resolvingSymlinksInPath().path == vault.root.path ? "" : vault.relative(dir)
        guard let folder, let moves = FileSelection(items).moves(into: folder) else {
            view.notice("Choose a destination inside the open folder.")
            return
        }
        relocate(moves)
    }
    func saveAffectedEditors(_ selection: FileSelection) -> Bool {
        guard let session else { return false }
        return session.workspaces.allSatisfy { workspace in
            selection.root(of: workspace.current) == nil || workspace.flush(updateName: false)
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
            workspace.creations.updatePaths(transform)
            workspace.updateHistoryPaths(transform)
        }
        if let last = prefs.string(forKey: key + "file") { prefs.set(transform(last), forKey: key + "file") }
    }

    @discardableResult func relocate(_ item: Entry, to path: String, matching expected: OpenFile? = nil) -> Bool {
        guard path != item.path else { return false }
        return relocate([FileMove(item: item, destination: path)], matching: expected)
    }

    @discardableResult func relocate(_ moves: [FileMove], matching expected: OpenFile? = nil) -> Bool {
        guard let vault, !moves.isEmpty else { return false }
        let selection = FileSelection(moves.map(\.item))
        guard saveAffectedEditors(selection) else { return false }
        // Check the complete batch before moving anything. A collapsed
        // destination may contain names that the outline hasn't loaded.
        var targets = [FileTarget]()
        var names = Set<String>()
        let caseSensitive =
            moves.count > 1
            && (try? vault.root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                .volumeSupportsCaseSensitiveNames == true
        for move in moves {
            let item = move.item
            let path = move.destination
            guard let target = FileTarget(item, in: vault), !item.contains(path.parentPath),
                vault.validDestination(path, from: item.path)
            else {
                view.notice("An item has moved or the destination is invalid.")
                return false
            }
            if moves.count > 1 {
                var info = stat()
                guard names.insert(caseSensitive ? path : path.lowercased()).inserted,
                    lstat(vault.url(path).path, &info) != 0 && errno == ENOENT
                else {
                    view.notice("“\(item.name)” already exists in that folder.")
                    return false
                }
            }
            targets.append(target)
        }
        var moved = [String: String]()
        defer {
            if !moved.isEmpty {
                updatePaths { value in
                    guard let root = selection.root(of: value), let path = moved[root] else { return value }
                    return path + value.dropFirst(root.count)
                }
                session?.events(Array(moved.keys) + moved.values)
            }
        }
        var name = ""
        do {
            for (move, target) in zip(moves, targets) {
                name = Entry(path: move.destination).name
                guard FileTarget(move.item, in: vault) == target else { throw StorageIssue.conflict }
                try coordinatedMove(from: target.url, to: vault.url(move.destination), matching: expected)
                moved[move.item.path] = move.destination
            }
            return true
        } catch StorageIssue.conflict {
            view.notice("An item changed on disk. Its name was left unchanged.")
            checkExternalChange()
            return false
        } catch CocoaError.fileWriteFileExists {
            view.notice("“\(name)” already exists in that folder.")
            return false
        } catch {
            show(error)
            return false
        }
    }
    var trashSelection: [Entry] {
        if nav.treeFocused { return nav.selectedEntries }
        return current.isEmpty ? [] : [Entry(path: current)]
    }

    static func trashConfirmation(for items: [Entry]) -> NSAlert {
        let sheet = NSAlert()
        sheet.alertStyle = .warning
        if items.count == 1, let item = items.first {
            sheet.messageText = "Move “\(item.name)” to the Trash?"
            sheet.informativeText =
                item.directory
                ? "This will move the folder and everything inside it to the Trash."
                : "This will move the file to the Trash and close it in all Zirconia tabs."
        } else {
            sheet.messageText = "Move \(items.count) items to the Trash?"
            sheet.informativeText = "This includes the contents of selected folders. Open files will close in all tabs."
        }
        let move = sheet.addButton(withTitle: "Move to Trash")
        move.hasDestructiveAction = true
        move.keyEquivalent = ""
        let cancel = sheet.addButton(withTitle: "Cancel")
        sheet.window.defaultButtonCell = cancel.cell as? NSButtonCell
        return sheet
    }

    func trash(_ entries: [Entry], undoingCreation: Bool = false) {
        let selection = FileSelection(entries)
        guard let vault, window.attachedSheet == nil, !selection.items.isEmpty else { return }
        // Finish our own atomic writes before capturing the file identity.
        // A pending autosave can legitimately replace the inode.
        guard saveAffectedEditors(selection) else { return }
        // Flushing the last text undo may have just replaced the note.
        let creation = undoingCreation ? creations.next(redo: false) : nil
        if undoingCreation && creation?.item.path != selection.items.first?.path { return }
        let targets = selection.items.compactMap { FileTarget($0, in: vault) }
        guard targets.count == selection.items.count else {
            view.notice("An item has moved or is no longer available.")
            return
        }
        guard prefs.confirmTrash else { return moveToTrash(selection, targets: targets, undoing: creation) }
        Self.trashConfirmation(for: selection.items).beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, self.vault === vault else { return }
            guard self.saveAffectedEditors(selection) else { return }
            guard selection.items.compactMap({ FileTarget($0, in: vault) }) == targets else {
                self.view.notice("An item changed while the dialog was open. Nothing was deleted.")
                return
            }
            self.moveToTrash(selection, targets: targets, undoing: creation)
        }
    }

    private func moveToTrash(
        _ selection: FileSelection, targets: [FileTarget], undoing creation: CreationHistory.Creation?
    ) {
        guard let vault else { return }
        if let creation, targets.count != 1 || !creation.canRemove(targets[0]) {
            view.notice("This item changed after creation. It was left in place.")
            return
        }
        var removed = [Entry]()
        var failure: Error?
        for (item, target) in zip(selection.items, targets) {
            do {
                guard FileTarget(item, in: vault) == target else { throw StorageIssue.conflict }
                try manager.moveToTrash(target.url)
                removed.append(item)
            } catch {
                failure = error
                break
            }
        }
        if !removed.isEmpty {
            let deleted = FileSelection(removed)
            updatePaths { deleted.root(of: $0) == nil ? $0 : nil }
            if let creation { creations.removed(creation) }
            session?.events(removed.map(\.path))
        }
        if let failure { show(failure) }
    }

    func quickOpen() {
        guard let vault else { return }
        quick.show(in: window, vault: vault, prompt: "Search files and contents…") { [weak self] name, match in
            self?.open(name, search: match)
        }
    }
    func insertLink(embed: Bool = false) {
        guard file != nil, editor.markdown, let vault else { return }
        let r = editor.sourceSelection
        let alias = editor.source.slice(r).trimmed
        let original = current
        quick.show(
            in: window, vault: vault,
            prompt: embed ? "Choose a file or enter a URL…" : "Choose a file, URL or note#heading…",
            allowTarget: true
        ) { [weak self] target, _ in
            guard let self, self.current == original else { return }
            let media = MediaTarget(target)
            let (name, external) = vault.destination(target, from: original)
            let dest =
                name.map { "/" + $0.wikiComponent + (media.fragment.isEmpty ? "" : "#" + media.fragment.wikiComponent) }
                ?? external?.absoluteString ?? target
            if embed {
                self.editor.insertBlock("![[\(dest)]]")
            } else if let external {
                let label = alias.isEmpty ? external.host ?? target : alias
                self.editor.replace(r, with: "[\(label)](\(dest))")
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
        guard let target = MediaTarget.externalURL(input[0])?.absoluteString, MediaTarget(target).isRemote
        else {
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
