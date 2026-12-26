import SwiftUI
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

struct FileBundle {
    let token = UUID().uuidString
    let items: [Entry]
    let targets: [FileTarget]
    let vault: Vault
    let cut: Bool
    init(_ selection: [Entry], in vault: Vault, cut: Bool = false) throws {
        items = FileSelection(selection).items
        self.vault = vault
        self.cut = cut
        targets = try items.map {
            guard let current = FileTarget($0, in: vault), current.isCurrent else { throw StorageIssue.missing }
            return current
        }
    }
}

@MainActor @Observable final class ItemActions {
    var selecting = false
    var selected: [String: Entry] = [:]
    var anchor: String?
    var request = TreeRequest()
    var listing = SidebarRows()
    @ObservationIgnored var modifiers: UIKeyModifierFlags = []
    var dragging: FileBundle?
    var clipboard: FileBundle?
    var clipboardChange = -1
    var pendingTrash: FileBundle?
    var move: FileBundle?
    var rename: Entry?
    var parent = ""
    var name = ""
    var naming = false
    var icon: Entry?
    var busy = false
    var selection: [Entry] { selected.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } }
    func select(_ item: Entry) {
        selecting = true
        anchor = item.path
        if selected.removeValue(forKey: item.path) == nil { selected[item.path] = item }
    }
    func clear() {
        selecting = false
        selected.removeAll()
        anchor = nil
    }
    func reset() {
        clear()
        request = TreeRequest()
        listing = SidebarRows()
        dragging = nil
        clipboard = nil
        pendingTrash = nil
        move = nil
        rename = nil
        icon = nil
    }
    func name(_ item: Entry?, in folder: String = "") {
        rename = item
        name = item?.name ?? "Untitled Folder"
        parent = folder
        naming = true
    }
    func canPaste(in vault: Vault) -> Bool {
        clipboard?.vault === vault && clipboardChange == UIPasteboard.general.changeCount
    }
}

extension NoteTab {
    var hasUndo: Bool { canUndo || creations.next(redo: false) != nil }
    var hasRedo: Bool { canRedo || creations.next(redo: true) != nil }

    func record(_ item: Entry, data: Data?, redo: Bool = false) {
        guard let vault = book.vault, let target = FileTarget(item, in: vault) else { return }
        buffer?.endTyping()
        let creation = CreationHistory.Creation(
            item: item, target: target, original: data, document: item.directory ? file : nil,
            depth: item.directory ? buffer?.undoDepth ?? 0 : 0)
        creations.record(creation, redo: redo)
    }

    func undoCreation(redo: Bool) -> CreationHistory.Creation? {
        guard let creation = creations.next(redo: redo) else { return nil }
        let available = redo ? canRedo : canUndo
        let depth = creation.document === file ? creation.depth : 0
        let current = buffer?.undoDepth ?? 0
        if !available || (redo ? current >= depth : current <= depth) { return creation }
        return nil
    }
}

extension Workspace {
    func undo(redo: Bool = false) {
        guard let tab = active else { return }
        if let creation = tab.undoCreation(redo: redo), let vault = tab.book.vault {
            Task {
                guard await tab.save(), let current = tab.undoCreation(redo: redo),
                    current.item.path == creation.item.path, let book = self.book,
                    tab.book === book, !files.busy
                else { return }
                files.busy = true
                defer { files.busy = false }
                do {
                    let items = NotebookItems(vault)
                    let item = current.item
                    if redo {
                        let data = current.original
                        _ = try await DispatchQueue.documents.perform { try items.create(item, contents: data) }
                        tab.record(item, data: data, redo: true)
                        book.refresh([item.path])
                        if !item.directory {
                            compact = .detail
                            await tab.open(item.path, selection: NSRange(location: 2, length: 0), edit: true)
                        }
                    } else {
                        guard
                            !book.members.contains(where: {
                                $0.dirty && ($0.path == item.path || $0.path.hasPrefix(item.path + "/"))
                            })
                        else {
                            throw StorageIssue.conflict
                        }
                        try await DispatchQueue.documents.perform {
                            guard let target = FileTarget(item, in: vault), current.canRemove(target) else {
                                throw StorageIssue.conflict
                            }
                            try items.trash(target, allow: current.canRemove)
                        }
                        book.moved(item.path, to: nil)
                        tab.creations.removed(current)
                        expanded.remove(item.path)
                    }
                } catch { self.error = error.localizedDescription }
            }
        } else if redo {
            tab.buffer?.redo()
        } else {
            tab.buffer?.undo()
        }
    }

    func finishNaming() {
        guard let tab = active, let vault = tab.book.vault else { return }
        do {
            let name = try NotebookItems.name(files.name)
            if let entry = files.rename {
                let rename = FileRename(entry, to: name)
                let path = entry.path.parentPath.ns.appendingPathComponent(rename.name)
                guard path != entry.path else { return }
                let list = try FileBundle([entry], in: vault)
                relocate(list, [FileMove(item: entry, destination: path)], rename: rename)
            } else {
                let folder = files.parent
                let item = Entry(path: folder.ns.appendingPathComponent(name), directory: true)
                Task {
                    do {
                        _ = try await DispatchQueue.documents.perform {
                            try NotebookItems(vault).create(item, contents: nil)
                        }
                        tab.record(item, data: nil)
                        if !folder.isEmpty { expanded.insert(folder) }
                        tab.book.refresh([item.path])
                    } catch { self.error = error.localizedDescription }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func copyFiles(_ entries: [Entry], cut: Bool) {
        guard let vault = book?.vault else { return }
        do {
            let group = try FileBundle(entries, in: vault, cut: cut)
            if !cut {
                let providers = group.targets.compactMap { NSItemProvider(contentsOf: $0.url) }
                UIPasteboard.general.setItemProviders(providers, localOnly: true, expirationDate: nil)
            }
            files.clipboard = group
            files.clipboardChange = UIPasteboard.general.changeCount
            files.clear()
        } catch { self.error = error.localizedDescription }
    }

    func pasteFiles(into folder: String) {
        guard let vault = book?.vault, files.canPaste(in: vault), let group = files.clipboard else { return }
        if group.cut {
            move(group, into: folder)
        } else {
            Task {
                guard !files.busy, let book, book.vault === vault else { return }
                files.busy = true
                defer {
                    files.busy = false
                    book.refresh([folder])
                    files.clear()
                }
                do {
                    try await DispatchQueue.documents.perform {
                        for (entry, target) in zip(group.items, group.targets) {
                            _ = try NotebookItems(vault).copy(entry, into: folder, matching: target)
                        }
                    }
                    if !folder.isEmpty { expanded.insert(folder) }
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    // A selection may include a folder containing open notes in other windows.
    private func saveSelection(_ group: FileBundle, updateName: Bool) async throws -> [String: OpenFile] {
        guard let book, book.vault === group.vault else { throw StorageIssue.conflict }
        let roots = FileSelection(group.items)
        var saved = [String: OpenFile]()
        for tab in book.members where roots.root(of: tab.path) != nil {
            if tab.dirty { saved[tab.path] = tab.file }
            guard await tab.save(updateName: updateName), self.book === book else { throw StorageIssue.conflict }
        }
        return saved
    }

    func duplicateFiles(_ entries: [Entry]) async {
        guard let book, let vault = book.vault, !entries.isEmpty, !files.busy else { return }
        files.busy = true
        defer { files.busy = false }
        do {
            let group = try FileBundle(entries, in: vault)
            let saved = try await saveSelection(group, updateName: false)
            let results = try await DispatchQueue.documents.perform {
                let items = NotebookItems(vault)
                let sources = try zip(group.items, group.targets).map { item, target in
                    guard let current = FileTarget(item, in: vault), current.isCurrent,
                        current == target || saved[item.path]?.matchesDisk(at: current.url) == true
                    else { throw StorageIssue.conflict }
                    return (item, current)
                }
                return sources.map { item, target in
                    Result { try items.duplicate(item, matching: target) }
                }
            }
            // A provider can reject one item after preflight. Refresh all the
            // copies it did publish, even if a different copy failed.
            let copies = results.compactMap { try? $0.get().path }
            if !copies.isEmpty { book.refresh(copies) }
            guard self.book === book else { return }
            files.clear()
            for result in results { _ = try result.get() }
        } catch {
            if self.book === book { self.error = error.localizedDescription }
        }
    }

    func chooseMove(_ entries: [Entry]) {
        guard let vault = book?.vault else { return }
        do {
            files.move = try FileBundle(entries, in: vault)
            panel = .move
        } catch { self.error = error.localizedDescription }
    }

    func move(_ group: FileBundle, into folder: String) {
        panel = nil
        guard let moves = FileSelection(group.items).moves(into: folder) else {
            error = "Choose a different destination outside the selected folders."
            return
        }
        relocate(group, moves)
    }

    private func relocate(_ group: FileBundle, _ moves: [FileMove], rename: FileRename? = nil) {
        guard let book, let vault = book.vault, group.vault === vault, !files.busy else { return }
        files.busy = true
        Task {
            defer {
                files.busy = false
                files.clear()
            }
            do {
                let items = NotebookItems(vault)
                let saved = try await saveSelection(group, updateName: rename == nil)
                let expected = Dictionary(uniqueKeysWithValues: zip(group.items.map(\.path), group.targets))
                let targets = try await DispatchQueue.documents.perform { [saved] in
                    let targets = try items.preflight(moves)
                    for (move, target) in zip(moves, targets) {
                        // Our coordinated save can replace the file's inode.
                        let old = move.item.path
                        guard expected[old] == target || saved[old]?.matchesDisk(at: target.url) == true else {
                            throw StorageIssue.conflict
                        }
                    }
                    return targets
                }
                for (move, target) in zip(moves, targets) {
                    try await DispatchQueue.documents.perform { try items.move(move, matching: target) }
                    let old = move.item.path
                    let destination = move.destination
                    book.moved(old, to: destination)
                    if let rename, rename.title != nil {
                        await addTitle(rename, at: destination, in: book, original: target)
                    }
                    if self.book === book {
                        expanded = Set(
                            expanded.map { path in
                                path == old || path.hasPrefix(old + "/")
                                    ? destination + path.dropFirst(old.count) : path
                            })
                        if !destination.parentPath.isEmpty { expanded.insert(destination.parentPath) }
                    }
                }
                if group.cut { files.clipboard = nil }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func addTitle(_ rename: FileRename, at path: String, in book: Notebook, original: FileTarget) async {
        guard let vault = book.vault else { return }
        do {
            if let tab = book.members.first(where: { $0.path == path && $0.buffer?.markdown == true }),
                let buffer = tab.buffer
            {
                let source = buffer.source
                let revision = buffer.revision
                let edit = try await DispatchQueue.documents.perform { try rename.initialHeading(in: source) }
                guard let edit else { return }
                guard tab.path == path, tab.buffer === buffer, buffer.revision == revision, !tab.conflict else {
                    throw StorageIssue.conflict
                }
                buffer.replace(edit.range, with: edit.text, reveal: false)
                guard await tab.save(updateName: false) else { throw StorageIssue.conflict }
            } else {
                let url = vault.url(path)
                try await DispatchQueue.documents.perform {
                    guard let target = FileTarget(url: url, directory: false), original.identifies(target) else {
                        throw StorageIssue.conflict
                    }
                    let file = try OpenFile(url: url, localOnly: true)
                    let source = file.decoded.content
                    guard file.canRoundTrip, let patch = try rename.initialHeading(in: source) else { return }
                    guard target.isCurrent else { throw StorageIssue.conflict }
                    try file.save(source.replacing(patch.range, with: patch.text))
                }
            }
            for tab in book.members where tab.path == path { tab.checkExternal() }
            for tab in book.members { tab.creations.saved(path, in: vault) }
            book.schedule([path], contentsOnly: true)
        } catch {
            self.error = "The file was renamed, but its title could not be added. \(error.localizedDescription)"
        }
    }

    func requestTrash(_ entries: [Entry]) {
        guard let vault = book?.vault else { return }
        do {
            let group = try FileBundle(entries, in: vault)
            if UserDefaults.standard.bool(forKey: "confirmTrash") { files.pendingTrash = group } else { trash(group) }
        } catch { self.error = error.localizedDescription }
    }

    func trash(_ group: FileBundle) {
        guard !files.busy, let book, let vault = book.vault, group.vault === vault else { return }
        files.busy = true
        Task {
            defer {
                files.busy = false
                files.clear()
            }
            let selected = FileSelection(group.items)
            do {
                for tab in book.members where selected.root(of: tab.path) != nil {
                    if !(await tab.save()) { throw StorageIssue.conflict }
                }
                for (item, target) in zip(group.items, group.targets) {
                    try await DispatchQueue.documents.perform { try NotebookItems(vault).trash(target) }
                    book.moved(item.path, to: nil)
                    expanded.remove(item.path)
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
