import Foundation
import ZirconiaCore
import ZirconiaShared

/// Providers can lack a Recently Deleted location. Keep the item on its
/// original volume in that case. The search engine excludes hidden folders.
package struct RecoveredItem: Identifiable {
    package let id: String
    package let original: String
    package let target: FileTarget
    package let date: Date
}

extension NotebookItems {
    private static let recovery = ".Zirconia-Trash"

    private func bin(_ create: Bool) throws -> FileTarget {
        let url = vault.url(Self.recovery)
        guard vault.relative(url) == Self.recovery else { throw StorageIssue.conflict }
        if create && !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        return try folder(Self.recovery)
    }

    package func recoverable(_ target: FileTarget, allow: (FileTarget) -> Bool = { _ in true }) throws {
        guard let original = vault.relative(target.url), target.isCurrent, allow(target),
            original.split(separator: "/").first != Substring(Self.recovery)
        else { throw StorageIssue.conflict }
        let root = try bin(true)
        let id = UUID().uuidString
        let directory = root.url.appendingPathComponent(id, isDirectory: true)
        guard root.isCurrent else { throw StorageIssue.conflict }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let box = try folder(Self.recovery + "/" + id)
        let name = target.url.lastPathComponent
        _ = try Self.name(name)
        try Data(original.utf8).write(to: directory.appendingPathComponent(".origin"), options: .withoutOverwriting)
        let to = directory.appendingPathComponent(name)
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<Void, Error>?
        coordinator.coordinate(
            writingItemAt: target.url, options: .forMoving, writingItemAt: to, options: [], error: &error
        ) { item, destination in
            result = Result {
                guard target.isCurrent, allow(target), box.isCurrent, item.standardizedFileURL.path == target.url.path,
                    destination.standardizedFileURL.path == to.path
                else { throw StorageIssue.conflict }
                try FileManager.default.moveItem(at: item, to: destination)
                coordinator.item(at: item, didMoveTo: destination)
            }
        }
        if let error { throw error }
        guard let result else { throw StorageIssue.missing }
        try result.get()
    }

    package func recentlyRemoved() throws -> [RecoveredItem] {
        guard FileManager.default.fileExists(atPath: vault.url(Self.recovery).path) else { return [] }
        let root = try bin(false)
        let urls = try FileManager.default.contentsOfDirectory(
            at: root.url, includingPropertiesForKeys: [.creationDateKey], options: [])
        return urls.compactMap { listed -> RecoveredItem? in
            let id = listed.lastPathComponent
            // Enumeration can return a different spelling of /private/var.
            // Build child URLs from the same canonical root as FileTarget.
            let url = vault.url(Self.recovery + "/" + id)
            let index = url.appendingPathComponent(".origin")
            guard UUID(uuidString: id) != nil, vault.relative(url) == Self.recovery + "/" + id,
                FileTarget(url: url, directory: true)?.isCurrent == true,
                FileTarget(url: index, directory: false)?.isCurrent == true,
                let bytes = try? index.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes < 16384,
                isLocalFile(index),
                let original = try? String(contentsOf: index, encoding: .utf8),
                !original.isEmpty,
                original.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                    (try? Self.name(String($0))) == String($0)
                })
            else { return nil }
            let file = url.appendingPathComponent(original.ns.lastPathComponent)
            guard let target = FileTarget(url: file, directory: false) ?? FileTarget(url: file, directory: true),
                target.isCurrent
            else { return nil }
            let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
            return RecoveredItem(id: id, original: original, target: target, date: date ?? .distantPast)
        }.sorted { $0.date > $1.date }
    }

    package func restore(_ recovery: RecoveredItem) throws -> String {
        let item = Entry(
            path: Self.recovery + "/" + recovery.id + "/" + recovery.target.url.lastPathComponent,
            directory: recovery.target.directory)
        let parent = (try? folder(recovery.original.parentPath)) != nil ? recovery.original.parentPath : ""
        let path = parent.ns.appendingPathComponent(item.name)
        let move = FileMove(item: item, destination: path)
        guard try preflight([move]).first == recovery.target else { throw StorageIssue.conflict }
        try self.move(move, matching: recovery.target)
        // Only unlink the metadata we wrote. rmdir refuses a nonempty box.
        let box = recovery.target.url.deletingLastPathComponent()
        let marker = box.appendingPathComponent(".origin")
        if vault.relative(box) == item.path.parentPath, FileTarget(url: marker, directory: false)?.isCurrent == true {
            _ = unlink(marker.path)
            _ = rmdir(box.path)
        }
        return path
    }
}
