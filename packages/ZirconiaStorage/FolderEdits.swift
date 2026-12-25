import Foundation
import ZirconiaCore

package struct FolderQuery: Equatable {
    package init(search: TextQuery, replacement: String, include: String, exclude: String) {
        self.search = search
        self.replacement = replacement
        self.include = include
        self.exclude = exclude
    }

    package let search: TextQuery
    package let replacement, include, exclude: String

    /// A path filter entered from a folder's context menu must be literal,
    /// even for directory names containing commas or wildcard characters.
    package static func mask(for folder: String) -> String {
        "/" + folder.map { "\\*?[],".contains($0) ? "\\" + String($0) : String($0) }.joined() + "/"
    }

    /// Scan and stage on a worker. The index can rule files out. Only a
    /// coordinated read of an actual file can produce a writable preview.
    package func preview(in vault: Vault, after: String = "", progress: Progress) throws -> FolderPreview {
        var options = search.options
        options["include"] = include
        options["exclude"] = exclude
        options["replacement"] = replacement
        options["afterPath"] = after
        let index = after.isEmpty ? try vault.scan() : try vault.status()
        if progress.isCancelled { throw CancellationError() }
        let candidates = try vault.candidates(options)
        progress.totalUnitCount = Int64(candidates.paths.count)
        var result = FolderPreview()
        result.next = candidates.next
        if index.failed > 0 { result.issues.append("\(index.failed) items could not be indexed.") }
        if candidates.deferred > 0 { result.issues.append("\(candidates.deferred) cloud files are offline.") }
        if candidates.oversized > 0 { result.issues.append("\(candidates.oversized) files exceed 16 MB.") }
        var bytes = 0
        var last = after
        for path in candidates.paths {
            if progress.isCancelled { throw CancellationError() }
            defer {
                last = path
                progress.completedUnitCount += 1
            }
            let url = vault.url(path)
            guard vault.relative(url) == path else {
                result.issues.append("\(path) moved or is outside this folder.")
                continue
            }
            let change: FolderChange?
            do {
                change = try autoreleasepool {
                    let file = try OpenFile(url: url, localOnly: true)
                    let original = file.decoded.content
                    let edit = try search.match(in: original, replacing: replacement, all: true)
                    guard edit.count > 0 else { return nil }
                    guard file.canRoundTrip else {
                        throw AppError("Mixed line endings or encoding. Edit this file individually.")
                    }
                    let revised = edit.applying(to: original)
                    if revised.utf8.count > 2 * 1024 * 1024,
                        try file.decoded.data(revised).count > 16 * 1024 * 1024
                    {
                        throw AppError("The new text would exceed 16 MB.")
                    }
                    let eligible = !revised.utf8.elementsEqual(original.utf8)
                    let input = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? original.utf8.count
                    bytes += original.utf8.count + revised.utf8.count + input
                    return FolderChange(path: path, file: file, revised: revised, count: edit.count, eligible: eligible)
                }
            } catch {
                result.issues.append("\(path) — \(error.localizedDescription)")
                continue
            }
            if bytes > 64 * 1024 * 1024, !result.files.isEmpty {
                // Reread the unreviewed file as the first item of the next
                // page. Never split a document across two write operations.
                result.next = last
                break
            }
            if let change { result.files.append(change) }
        }
        return result
    }
}

package struct FolderChange {
    package let path: String
    package let file: OpenFile
    package let revised: String
    package let count: Int
    package let eligible: Bool
    package var original: String { file.decoded.content }
}

package struct FolderPreview {
    package var files = [FolderChange]()
    package var issues = [String]()
    package var next: String?

    /// Return only files actually written. Undo is confined to this list,
    /// and checks the post-edit bytes exactly as the forward edit did.
    package static func write(
        _ selected: [FolderChange], in vault: Vault, undo: Bool, busy: Set<String>, progress: Progress
    )
        -> FolderPreview
    {
        progress.totalUnitCount = Int64(selected.count)
        var completed = FolderPreview()
        for item in selected where item.eligible {
            defer { progress.completedUnitCount += 1 }
            do {
                try autoreleasepool {
                    guard !busy.contains(item.path), vault.relative(item.file.url) == item.path else {
                        throw StorageIssue.conflict
                    }
                    try item.file.save(undo ? item.original : item.revised)
                }
                completed.files.append(item)
            } catch {
                completed.issues.append("\(item.path) — \(error.localizedDescription)")
            }
        }
        return completed
    }
}
