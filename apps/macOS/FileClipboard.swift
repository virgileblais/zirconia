import AppKit
import ZirconiaCore
import ZirconiaShared
import ZirconiaStorage

/// Publish standard file URLs for Finder. A move can only originate from
/// our own Cut command, while that exact clipboard is still current.
final class FileClipboard {
    struct Contents {
        let root: URL
        let selection: FileSelection
        let sources: [FileTarget]
        let cut: Bool
        let change: Int
    }

    let board: NSPasteboard
    private var saved: Contents?

    init(testing: Bool) { board = testing ? .withUniqueName() : .general }
    deinit { if board.name != .general { board.releaseGlobally() } }

    func write(_ selection: FileSelection, in vault: Vault, cut: Bool) -> Bool {
        let sources = selection.items.compactMap { FileTarget($0, in: vault) }
        guard !sources.isEmpty, sources.count == selection.items.count else { return false }
        board.clearContents()
        guard board.writeObjects(sources.map { $0.url as NSURL }) else { return false }
        saved = Contents(root: vault.root, selection: selection, sources: sources, cut: cut, change: board.changeCount)
        return true
    }

    func contents(in vault: Vault) -> Contents? {
        guard let saved, saved.change == board.changeCount, !saved.cut || saved.root == vault.root else { return nil }
        return saved
    }

    func finishCut(_ contents: Contents) {
        guard contents.cut, contents.change == board.changeCount else { return }
        saved = nil
        board.clearContents()
    }
}

extension Workspace {
    func copyFiles(_ items: [Entry], cut: Bool) {
        let selection = FileSelection(items)
        guard let vault, !selection.items.isEmpty, saveAffectedEditors(selection) else { return }
        guard manager.clipboard.write(selection, in: vault, cut: cut) else {
            view.notice("An item has moved or is no longer available.")
            return
        }
        let count = selection.items.count
        let label = count == 1 ? "1 item" : "\(count) items"
        view.notice(cut ? "Cut \(label). Paste to move." : "Copied \(label)")
    }

    var canPasteFiles: Bool {
        guard let vault else { return false }
        return manager.clipboard.contents(in: vault) != nil
    }

    func pasteFiles(in folder: String) {
        guard let vault, let contents = manager.clipboard.contents(in: vault) else { return }
        let url = vault.url(folder)
        guard folder.isEmpty || vault.relative(url) == folder,
            let destination = FileTarget(url: url, directory: true),
            !contents.sources.contains(where: { url.path == $0.url.path || url.path.hasPrefix($0.url.path + "/") })
        else {
            view.notice("Choose a folder outside the selection.")
            return
        }
        guard contents.sources.allSatisfy(\.isCurrent) else {
            view.notice("An item changed or moved. Select it again.")
            return
        }
        if contents.cut {
            guard let moves = contents.selection.moves(into: folder) else {
                view.notice("Choose a different folder or check for duplicate names.")
                return
            }
            if relocate(moves) {
                manager.clipboard.finishCut(contents)
                if !folder.isEmpty { nav.expandFolders([folder]) }
            }
        } else {
            let copies = contents.sources.map {
                FileCopy(source: $0, destination: destination, folder: folder, name: $0.url.lastPathComponent)
            }
            publishCopies(copies, in: vault, pasteFolder: folder)
        }
    }

    private struct FileCopy {
        let source: FileTarget
        let destination: FileTarget
        let folder: String
        let name: String
    }

    func duplicateFiles(_ items: [Entry]) {
        let selection = FileSelection(items)
        guard let vault, !selection.items.isEmpty, saveAffectedEditors(selection) else { return }
        var copies = [FileCopy]()
        for item in selection.items {
            let folder = item.path.parentPath
            guard let source = FileTarget(item, in: vault),
                let destination = FileTarget(url: vault.url(folder), directory: true)
            else {
                view.notice("An item has moved or is no longer available.")
                return
            }
            let ext = item.directory ? "" : item.name.ns.pathExtension
            let name = ext.isEmpty ? item.name + " copy" : item.name.ns.deletingPathExtension + " copy." + ext
            copies.append(FileCopy(source: source, destination: destination, folder: folder, name: name))
        }
        publishCopies(copies, in: vault, pasteFolder: nil)
    }

    private func publishCopies(_ copies: [FileCopy], in vault: Vault, pasteFolder: String?) {
        pendingFileOperations += 1
        view.notice(pasteFolder == nil ? "Duplicating…" : "Copying…")
        attachments.async { [weak self] in
            let results = copies.map { copy in
                Result {
                    let name = try publishItem(
                        copy.name, in: copy.destination, isDirectory: copy.source.directory
                    ) { staged in
                        try coordinatedCopy(from: copy.source.url, to: staged, matching: copy.source)
                    }
                    return copy.folder.ns.appendingPathComponent(name)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.finishFileOperation() }
                let paths = results.compactMap { try? $0.get() }
                if self.vault === vault && !paths.isEmpty {
                    if let pasteFolder, !pasteFolder.isEmpty { self.nav.expandFolders([pasteFolder]) }
                    self.session?.events(paths)
                    let count = paths.count == 1 ? "1 item" : "\(paths.count) items"
                    self.view.notice(count + (pasteFolder == nil ? " duplicated" : " pasted"))
                }
                for case .failure(let error) in results {
                    self.show(error)
                    break
                }
            }
        }
    }
}
