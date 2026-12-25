import AppKit
import ZirconiaCore
import ZirconiaStorage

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
