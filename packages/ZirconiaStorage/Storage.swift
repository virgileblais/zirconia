import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZirconiaCore

package enum StorageIssue: LocalizedError {
    case conflict, missing, invalidEncoding
    package var errorDescription: String? {
        switch self {
        case .conflict: return "Another window, app or sync provider changed this file."
        case .missing: return "The file was moved or deleted outside Zirconia."
        case .invalidEncoding: return "This file is binary or does not use a supported Unicode encoding."
        }
    }
}

// Do not hydrate a cloud placeholder just to choose a default note.
package func isLocalFile(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
        && (info.st_flags & UInt32(SF_DATALESS)) == 0
}

// Detect replacements during a sheet, drag or clipboard operation without
// opening a file or hydrating a cloud placeholder.
package struct FileTarget: Equatable {
    package let url: URL
    package let directory: Bool
    private let device: dev_t
    private let inode: ino_t

    package init?(_ item: Entry, in vault: Vault) {
        let url = vault.url(item.path)
        guard !item.path.isEmpty, vault.relative(url) == item.path else { return nil }
        self.init(url: url, directory: item.directory)
    }

    package init?(url: URL, directory: Bool) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { return nil }
        self.url = url
        self.directory = directory
        device = info.st_dev
        inode = info.st_ino
    }

    package var isCurrent: Bool {
        url.standardizedFileURL.resolvingSymlinksInPath().path == url.path
            && Self(url: url, directory: directory) == self
    }

    package func identifies(_ other: FileTarget) -> Bool {
        device == other.device && inode == other.inode && directory == other.directory
    }
}

package struct FileText {
    package let content: String
    package let encoding: String.Encoding
    package let prefix: Data
    package let lineBreak: String

    package static func hasUnicodeBOM(_ data: Data) -> Bool {
        data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) || data.starts(with: [0, 0, 0xfe, 0xff])
    }
    package init(data: Data) throws {
        if data.starts(with: [0xff, 0xfe, 0, 0]) {
            prefix = Data([0xff, 0xfe, 0, 0])
            encoding = .utf32LittleEndian
        } else if data.starts(with: [0, 0, 0xfe, 0xff]) {
            prefix = Data([0, 0, 0xfe, 0xff])
            encoding = .utf32BigEndian
        } else if data.starts(with: [0xff, 0xfe]) {
            prefix = Data([0xff, 0xfe])
            encoding = .utf16LittleEndian
        } else if data.starts(with: [0xfe, 0xff]) {
            prefix = Data([0xfe, 0xff])
            encoding = .utf16BigEndian
        } else {
            prefix = data.starts(with: [0xef, 0xbb, 0xbf]) ? Data([0xef, 0xbb, 0xbf]) : Data()
            encoding = .utf8
        }
        guard let string = String(data: data.dropFirst(prefix.count), encoding: encoding),
            !string.utf8.contains(0)
        else { throw StorageIssue.invalidEncoding }
        lineBreak = string.contains("\r\n") ? "\r\n" : string.contains("\r") ? "\r" : "\n"
        content = string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    package func data(_ source: String) throws -> Data {
        let text = lineBreak == "\n" ? source : source.replacingOccurrences(of: "\n", with: lineBreak)
        guard let body = text.data(using: encoding) else { throw StorageIssue.invalidEncoding }
        return prefix + body
    }
}

package final class OpenFile: @unchecked Sendable {
    package private(set) var url: URL
    package let decoded: FileText
    private let io = DispatchQueue(label: "Zirconia.write", qos: .userInitiated)
    private let revisionLock = NSLock()
    private var requestedRevision: UInt64 = 0
    private var lastWritten: Data
    private var saved: String

    // Bulk edits may touch only the exact local, regular file in the preview.
    // Revalidate inside coordination too, including on an attempted undo.
    private let localOnly: Bool
    private static func requireLocal(_ file: URL, expected: URL) throws {
        var metadata = stat()
        guard file.standardizedFileURL.resolvingSymlinksInPath().path == expected.path,
            isLocalFile(file), lstat(file.path, &metadata) == 0, metadata.st_size <= 16 * 1024 * 1024
        else { throw AppError("This path no longer identifies an eligible local file.") }
    }
    package var canRoundTrip: Bool {
        io.sync { (try? decoded.data(decoded.content)) == lastWritten }
    }

    package init(url: URL, localOnly: Bool = false) throws {
        self.url = url
        self.localOnly = localOnly
        if localOnly { try Self.requireLocal(url, expected: url) }
        // File coordination gives providers a chance to materialize a requested file.
        var error: NSError?
        var read: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { file in
            read = Result {
                if localOnly { try Self.requireLocal(file, expected: url) }
                return try Data(contentsOf: file)
            }
        }
        if let error { throw error }
        guard let data = try read?.get() else { throw StorageIssue.missing }
        decoded = try FileText(data: data)
        saved = decoded.content
        lastWritten = data
    }

    private func write(_ content: String, overwrite: Bool) throws {
        // Swift String equality folds canonically equivalent Unicode. Source
        // files must preserve exact bytes, including normalization changes.
        if !overwrite && saved.utf8.elementsEqual(content.utf8) { return }
        if localOnly { try Self.requireLocal(url, expected: url) }
        let bytes = try decoded.data(content)
        if localOnly && bytes.count > 16 * 1024 * 1024 {
            throw AppError("The new text would exceed 16 MB.")
        }
        var error: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { path in
            do {
                if localOnly { try Self.requireLocal(path, expected: url) }
                if !overwrite {
                    guard FileManager.default.fileExists(atPath: path.path) else { throw StorageIssue.missing }
                    guard try Data(contentsOf: path) == lastWritten else { throw StorageIssue.conflict }
                }
                try bytes.write(to: path, options: .atomic)
                lastWritten = bytes
                saved = content
            } catch { writeError = error }
        }
        if let error {
            if !overwrite && !FileManager.default.fileExists(atPath: url.path) { throw StorageIssue.missing }
            throw error
        }
        if let writeError { throw writeError }
    }
    package func save(_ content: String, overwrite: Bool = false) throws {
        try io.sync { try write(content, overwrite: overwrite) }
    }
    package func retarget(_ url: URL) { io.sync { self.url = url } }
    package func matchesDisk(at path: URL) -> Bool { io.sync { (try? Data(contentsOf: path)) == lastWritten } }
    package func scheduleSave(_ content: String, completion: @escaping (Error?) -> Void) {
        // A slow provider must not force a write of every intermediate
        // keystroke. Only the newest pending revision needs to reach disk.
        let revision = revisionLock.withLock {
            requestedRevision &+= 1
            return requestedRevision
        }
        io.async {
            guard self.revisionLock.withLock({ self.requestedRevision == revision }) else { return }
            do {
                try self.write(content, overwrite: false)
                DispatchQueue.main.async { completion(nil) }
            } catch { DispatchQueue.main.async { completion(error) } }
        }
    }
    package func checkExternalChange(_ completion: @escaping (Bool) -> Void) {
        io.async {
            var error: NSError?
            var changed = true
            NSFileCoordinator().coordinate(readingItemAt: self.url, options: [], error: &error) { item in
                changed = (try? Data(contentsOf: item)) != self.lastWritten
            }
            let result = changed || error != nil
            DispatchQueue.main.async { completion(result) }
        }
    }
}

/// Give sync providers a single move notification. Never replace an existing
/// destination or automatically rename a version changed by another writer.
package func coordinatedMove(from: URL, to: URL, matching expected: OpenFile? = nil) throws {
    let coordinator = NSFileCoordinator()
    var error: NSError?
    var result: Result<Void, Error>?
    coordinator.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: [], error: &error) {
        source, destination in
        result = Result {
            if let expected, !expected.matchesDisk(at: source) { throw StorageIssue.conflict }
            try FileManager.default.moveItem(at: source, to: destination)
            coordinator.item(at: source, didMoveTo: destination)
        }
    }
    if let error { throw error }
    guard let result else { throw StorageIssue.missing }
    try result.get()
}

package enum IncomingAttachment {
    case file(URL)
    case image(Data)
}

package enum AttachmentStore {
    package static func store(_ item: IncomingAttachment, into vault: Vault) throws -> String {
        switch item {
        case .image(let data):
            // Clipboard images often have several advertised types. Check the
            // encoded bytes before choosing an extension or creating a file.
            guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                CGImageSourceGetCount(image) > 0, let identifier = CGImageSourceGetType(image),
                let type = UTType(identifier as String), type.conforms(to: .image),
                let ext = type.preferredFilenameExtension,
                CGImageSourceGetStatus(image) == .statusComplete
            else { throw AppError("The pasted image is incomplete or unreadable.") }
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let name = "Pasted image \(date.string(from: Date())).\(ext)"
            return try publish(name, into: vault) { try data.write(to: $0, options: .withoutOverwriting) }
        case .file(let original):
            let source = original.resolvingSymlinksInPath()
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw AppError("Choose a regular file to embed.")
            }
            if let local = vault.relative(source) { return local }
            return try publish(source.lastPathComponent, into: vault) { try coordinatedCopy(from: source, to: $0) }
        }
    }

    private static func publish(_ original: String, into vault: Vault, write: (URL) throws -> Void) throws -> String {
        let directory = vault.url("Attachments")
        guard vault.relative(directory) == "Attachments" else {
            throw AppError("Choose a local Attachments folder.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let target = FileTarget(url: directory, directory: true) else { throw StorageIssue.missing }
        return "Attachments/" + (try publishItem(original, in: target, write: write))
    }
}

package func coordinatedCopy(from source: URL, to staged: URL, matching target: FileTarget? = nil) throws {
    var readError: NSError?
    var result: Result<Void, Error>?
    NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &readError) { url in
        result = Result {
            if let target, url.standardizedFileURL.resolvingSymlinksInPath().path != source.path || !target.isCurrent {
                throw StorageIssue.conflict
            }
            try FileManager.default.copyItem(at: url, to: staged)
        }
    }
    if let readError { throw readError }
    guard let result else { throw StorageIssue.missing }
    try result.get()
}

// Stage on the destination volume so a provider only sees complete items.
// moveItem refuses to replace a name that arrived during the copy.
package func publishItem(
    _ original: String, in folder: FileTarget, isDirectory: Bool = false, write: (URL) throws -> Void
)
    throws -> String
{
    let files = FileManager.default
    let staging = try files.url(
        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder.url, create: true)
    defer { try? files.removeItem(at: staging) }
    let staged = staging.appendingPathComponent(original)
    try write(staged)
    let base = isDirectory ? original : staged.deletingPathExtension().lastPathComponent
    let ext = isDirectory || staged.pathExtension.isEmpty ? "" : "." + staged.pathExtension
    var counter = 1
    while true {
        guard folder.isCurrent else { throw StorageIssue.conflict }
        let name = counter == 1 ? original : "\(base) \(counter)\(ext)"
        do {
            try files.moveItem(at: staged, to: folder.url.appendingPathComponent(name))
            return name
        } catch CocoaError.fileWriteFileExists {
            counter += 1
        }
    }
}
