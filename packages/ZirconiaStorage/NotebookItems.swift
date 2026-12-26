import Foundation
import ZirconiaCore
import ZirconiaShared

/// Preflight selections as a group, then revalidate each item at the point
/// of use. A provider can reject an individual operation after preflight.
package struct NotebookItems {
    package let vault: Vault
    package init(_ vault: Vault) { self.vault = vault }

    package func folder(_ path: String) throws -> FileTarget {
        let url = vault.url(path)
        guard path.isEmpty || vault.relative(url) == path, let current = FileTarget(url: url, directory: true),
            current.isCurrent
        else { throw StorageIssue.missing }
        return current
    }

    package static func name(_ proposed: String) throws -> String {
        let name = proposed.trimmed
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
            !name.utf8.contains(0), name.utf8.count <= 255
        else {
            throw AppError("Enter a name without a slash, colon, or leading dot.")
        }
        return name
    }

    package func create(_ item: Entry, contents: Data?) throws -> FileTarget {
        let directory = try folder(item.path.parentPath)
        let name = try Self.name(item.name)
        let url = directory.url.appendingPathComponent(name)
        guard vault.relative(url) == item.path, (contents == nil) == item.directory else { throw StorageIssue.conflict }
        var error: NSError?
        var result: Result<FileTarget, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { destination in
            result = Result {
                guard directory.isCurrent, destination.standardizedFileURL.path == url.path else {
                    throw StorageIssue.conflict
                }
                if let contents {
                    try contents.write(to: destination, options: .withoutOverwriting)
                } else {
                    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
                }
                guard let target = FileTarget(item, in: vault) else { throw StorageIssue.missing }
                return target
            }
        }
        if let error { throw error }
        guard let result else { throw StorageIssue.missing }
        return try result.get()
    }

    package func newNote(in path: String) throws -> Entry {
        let parent = try folder(path)
        var index = 1
        while FileManager.default.fileExists(atPath: parent.url.appendingPathComponent("untitled-\(index).md").path) {
            index += 1
        }
        let item = Entry(path: path.ns.appendingPathComponent("untitled-\(index).md"))
        _ = try create(item, contents: Data("# ".utf8))
        return item
    }

    package func duplicate(_ item: Entry, matching expected: FileTarget? = nil) throws -> Entry {
        let ext = item.directory ? "" : item.name.ns.pathExtension
        let name = ext.isEmpty ? item.name + " copy" : item.name.ns.deletingPathExtension + " copy." + ext
        return try copy(item, named: name, into: item.path.parentPath, matching: expected)
    }

    package func copy(_ item: Entry, into path: String, matching expected: FileTarget? = nil) throws -> Entry {
        try copy(item, named: item.name, into: path, matching: expected)
    }

    private func copy(_ item: Entry, named name: String, into path: String, matching expected: FileTarget?) throws
        -> Entry
    {
        guard FileSelection([item]).root(of: path) == nil,
            let target = FileTarget(item, in: vault), target.isCurrent, expected == nil || expected == target
        else { throw StorageIssue.conflict }
        let parent = try folder(path)
        let result = try publishItem(name, in: parent, isDirectory: item.directory) { url in
            try coordinatedCopy(from: target.url, to: url, matching: target)
        }
        return Entry(path: path.ns.appendingPathComponent(result), directory: item.directory)
    }

    package func preflight(_ moves: [FileMove]) throws -> [FileTarget] {
        let selected = FileSelection(moves.map(\.item))
        guard selected.items.count == moves.count else { throw StorageIssue.conflict }
        var destinations = Set<String>()
        return try moves.map { move in
            let source = move.item.path
            let path = move.destination
            let name = try Self.name(path.ns.lastPathComponent)
            let parent = try folder(path.parentPath)
            guard selected.root(of: path.parentPath) == nil,
                vault.validDestination(path, from: source), path != source,
                parent.url.appendingPathComponent(name).path == vault.url(path).path,
                destinations.insert(path).inserted,
                let target = FileTarget(move.item, in: vault), target.isCurrent
            else { throw StorageIssue.conflict }
            if FileManager.default.fileExists(atPath: vault.url(path).path) {
                let same = source.parentPath == path.parentPath && source.caseInsensitiveCompare(path) == .orderedSame
                guard same, let existing = FileTarget(url: vault.url(path), directory: move.item.directory),
                    target.identifies(existing)
                else { throw CocoaError(.fileWriteFileExists) }
            }
            return target
        }
    }

    package func move(_ move: FileMove, matching target: FileTarget) throws {
        guard target.isCurrent, FileTarget(move.item, in: vault) == target,
            vault.validDestination(move.destination, from: move.item.path)
        else { throw StorageIssue.conflict }
        try coordinatedMove(from: target.url, to: vault.url(move.destination))
    }

    /// There is deliberately no irreversible delete fallback for providers
    /// that cannot move this item to Recently Deleted.
    package func trash(_ target: FileTarget, allow: (FileTarget) -> Bool = { _ in true }) throws {
        guard vault.relative(target.url) != nil else { throw StorageIssue.missing }
        // FileProvider coordinates its own move on a worker thread.
        // Holding an outer delete claim while waiting for it deadlocks.
        guard target.isCurrent, allow(target) else { throw StorageIssue.conflict }
        do {
            try FileManager.default.trashItem(at: target.url, resultingItemURL: nil)
        } catch let error as CocoaError {
            switch error.code {
            case .userCancelled, .fileWriteNoPermission, .fileReadNoPermission, .fileNoSuchFile, .fileReadNoSuchFile:
                throw error
            default:
                try recoverable(target, allow: allow)
            }
        }
    }
}
