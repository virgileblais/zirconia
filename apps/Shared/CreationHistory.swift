import Foundation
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
