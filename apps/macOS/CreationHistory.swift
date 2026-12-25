import AppKit
import ZirconiaCore
import ZirconiaStorage

/// The text editor clears its undo manager on every load. Keep creations in
/// the workspace instead, and remember where they fell between text edits.
struct CreationHistory {
    struct Creation {
        var item: Entry
        var target: FileTarget
        let original: Data?
        weak var document: OpenFile?
        let depth: Int

        func canRemove(_ current: FileTarget) -> Bool {
            guard target.identifies(current) else { return false }
            if let original {
                var info = stat()
                guard isLocalFile(current.url), lstat(current.url.path, &info) == 0, info.st_size == original.count
                else { return false }
                return (try? Data(contentsOf: current.url)) == original
            }
            return (try? FileManager.default.contentsOfDirectory(atPath: current.url.path).isEmpty) == true
        }
    }

    private var past = [Creation]()
    private var future = [Creation]()
    func next(redo: Bool) -> Creation? { redo ? future.last : past.last }
    mutating func discardRedo() { future.removeAll() }

    mutating func record(_ creation: Creation, redo: Bool) {
        if redo { _ = future.popLast() } else { discardRedo() }
        past.append(creation)
        if past.count > 100 { past.removeFirst() }
    }

    mutating func removed(_ creation: Creation) {
        // The shared path update already removed the entry from past.
        future.append(creation)
    }

    mutating func saved(_ path: String, in vault: Vault) {
        guard let index = past.lastIndex(where: { $0.item.path == path }),
            let current = FileTarget(past[index].item, in: vault)
        else { return }
        past[index].target = current
    }

    mutating func updatePaths(_ transform: (String) -> String?) {
        past = past.compactMap { creation in
            guard let path = transform(creation.item.path) else { return nil }
            var updated = creation
            updated.item.path = path
            return updated
        }
        // Undoing a parent folder should leave its children available for
        // redo once the folder has been recreated.
        for index in future.indices {
            if let path = transform(future[index].item.path) { future[index].item.path = path }
        }
    }
}

extension Workspace {
    private enum UndoAction {
        case text(UndoManager)
        case creation(CreationHistory.Creation)
    }

    private func undoAction(redo: Bool) -> UndoAction? {
        let creation = creations.next(redo: redo)
        if let field = window.firstResponder as? NSTextView, field.isFieldEditor {
            if let manager = field.undoManager, redo ? manager.canRedo : manager.canUndo { return .text(manager) }
            // Immediately after New Folder, the selected name hasn't been edited yet.
            guard !redo, let creation, nav.renamingPath == creation.item.path else { return nil }
            return .creation(creation)
        }
        let textAvailable = file != nil && (redo ? editor.undo.canRedo : editor.undo.canUndo)
        if let creation {
            let depth = creation.document === file ? creation.depth : 0
            if !textAvailable || (redo ? editor.undoDepth >= depth : editor.undoDepth <= depth) {
                return .creation(creation)
            }
        }
        return textAvailable ? .text(editor.undo) : nil
    }

    func canUndo(redo: Bool) -> Bool { undoAction(redo: redo) != nil }

    func undo(redo: Bool) {
        switch undoAction(redo: redo) {
        case .text(let manager):
            if redo { manager.redo() } else { manager.undo() }
        case .creation(let creation):
            if redo {
                guard flush() else { return }
                do {
                    try writeCreation(creation.item, contents: creation.original, redo: true)
                } catch CocoaError.fileWriteFileExists {
                    view.notice("“\(creation.item.name)” already exists. Nothing was replaced.")
                } catch { show(error) }
            } else {
                if nav.renamingPath == creation.item.path { nav.cancelRename() }
                trash([creation.item], undoingCreation: true)
            }
        case nil: break
        }
    }

    func writeCreation(_ item: Entry, contents: Data?, redo: Bool) throws {
        guard let vault else { throw StorageIssue.missing }
        let url = vault.url(item.path)
        guard vault.relative(url) == item.path else { throw StorageIssue.conflict }
        if let contents {
            try contents.write(to: url, options: .withoutOverwriting)
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        if let target = FileTarget(item, in: vault) {
            editor.endTypingGroup()
            let creation = CreationHistory.Creation(
                item: item, target: target, original: contents, document: item.directory ? file : nil,
                depth: item.directory ? editor.undoDepth : 0)
            creations.record(creation, redo: redo)
        }
        session?.events([item.path])
        if !item.directory { open(item.path, placeCaretAtEnd: true) }
    }
}
