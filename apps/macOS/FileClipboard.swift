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
            copyFiles(contents.sources, to: destination, in: folder, vault: vault)
        }
    }

    private func copyFiles(_ sources: [FileTarget], to destination: FileTarget, in folder: String, vault: Vault) {
        pendingFileOperations += 1
        view.notice("Copying…")
        attachments.async { [weak self] in
            let results = sources.map { source in
                Result {
                    let name = try publishItem(
                        source.url.lastPathComponent, in: destination, isDirectory: source.directory
                    ) { staged in
                        try coordinatedCopy(from: source.url, to: staged, matching: source)
                    }
                    return folder.ns.appendingPathComponent(name)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.finishFileOperation() }
                let paths = results.compactMap { try? $0.get() }
                if self.vault === vault && !paths.isEmpty {
                    if !folder.isEmpty { self.nav.expandFolders([folder]) }
                    self.session?.events(paths)
                    self.view.notice(paths.count == 1 ? "1 item pasted" : "\(paths.count) items pasted")
                }
                for case .failure(let error) in results {
                    self.show(error)
                    break
                }
            }
        }
    }
}
