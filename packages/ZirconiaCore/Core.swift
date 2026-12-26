import CryptoKit
import Foundation
import UniformTypeIdentifiers
import ZirconiaBridge
import ZirconiaShared

package struct AppError: LocalizedError {
    package let message: String
    package init(_ text: String) { message = text }
    package var errorDescription: String? { message }
}

func coreError(_ ptr: UnsafeMutablePointer<CChar>?) -> AppError {
    guard let ptr else { return AppError("The operation could not be completed.") }
    defer { z_free(ptr) }
    return AppError(String(cString: ptr))
}

func core<T: Decodable>(
    _ operation: String, _ input: String = "", _ options: String = "{}",
    vault: OpaquePointer? = nil
) throws -> T {
    guard !input.utf8.contains(0), !options.utf8.contains(0) else {
        throw AppError("Text contains a null character.")
    }
    var error: UnsafeMutablePointer<CChar>?
    guard let bytes = z_call(vault, operation, input, options, &error) else { throw coreError(error) }
    defer { z_free(bytes) }
    let data = Data(bytesNoCopy: bytes, count: strlen(bytes), deallocator: .none)
    return try JSONDecoder().decode(T.self, from: data)
}

func encodeJSON(_ object: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

package protocol SourceInterval {
    var start: Int { get }
    var end: Int { get }
}

extension SourceInterval {
    package var range: NSRange { NSRange(location: start, length: end - start) }
}

package struct Span: Decodable, SourceInterval {
    package var start, end: Int
    package var kind, arg: String
}

package struct Block: Decodable, SourceInterval {
    package var start, end: Int
    package var kind, target, label, icon, color: String
    package var width, height: Int
}

package struct Heading: Decodable, SourceInterval {
    package var start, body, end, level: Int
    package var title: String
}

package struct NoteLink: Decodable, SourceInterval {
    package var start, end: Int
    package var target, label: String
    package var embed: Bool
}

package struct Property: Decodable, SourceInterval {
    package var complex: Bool
    package var key, value: String
    package var start, end: Int
}

package struct Markdown: Decodable {
    package init(title: String? = nil) { self.title = title }

    package var title: String?
    package var spans: [Span] = []
    package var blocks: [Block] = []
    package var headings: [Heading] = []
    package var links: [NoteLink] = []
    package var fields: [Property] = []

    package static func parse(_ text: String) throws -> Markdown { try core("parse", text) }
    package static func firstTitle(_ text: String) -> String? { try? core("title", text) as String? }

    package static func filename(for title: String, extension suffix: String) -> String? {
        var name = title.trimmed.lowercased().precomposedStringWithCanonicalMapping
        if name.hasSuffix("." + suffix.lowercased()) { name.removeLast(suffix.count + 1) }
        let slug = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
        var result = ""
        let limit = 255 - suffix.utf8.count - 1
        for character in slug {
            if result.utf8.count + character.utf8.count > limit { break }
            result.append(character)
        }
        if result.last == "-" { result.removeLast() }
        return result.isEmpty ? nil : result + "." + suffix
    }
}

package struct Sheet: Decodable {
    package struct Rule: Decodable { package let col: Int }
    package let source: String
    package let headers, alignment, rowTitles: [String]
    package let rows, values, colors: [[String]]
    package let rules: [Rule]
    package static func read(_ text: String, action: [String: Any] = [:]) throws -> Sheet {
        try core("sheet", text, encodeJSON(action))
    }
}

package enum SearchScope: String {
    case all = "search"
    case names, contents, sidebar, quickOpen
}

package struct Entry: Decodable {
    package init(path: String, directory: Bool = false) {
        self.path = path
        self.directory = directory
    }

    package var path: String
    package var directory = false
    package var snippet = ""
    package var target = ""
    package var time: Int64?
    package var name: String { (path as NSString).lastPathComponent }
    package var title: String {
        FileKind(path) == .markdown && !directory ? (name as NSString).deletingPathExtension : name
    }
}

package struct FileOrder: Codable, Equatable {
    package init(key: Key = .name, descending: Bool = false) {
        self.key = key
        self.descending = descending
    }

    package enum Key: String, Codable, CaseIterable {
        case name, type, modified, created
        package var title: String {
            switch self {
            case .name: return "Name"
            case .type: return "File Type"
            case .modified: return "Date Modified"
            case .created: return "Date Created"
            }
        }
        package var isDate: Bool { self == .modified || self == .created }
    }
    package var key: Key = .name
    package var descending = false
}

package struct FileCandidates: Decodable {
    package let paths: [String]
    package let next: String?
    package let deferred, oversized: Int
}

package struct IndexState: Decodable {
    package let busy: Bool
    package let visited, indexed, failed, deferred, total: Int
}

package enum FileKind: String {
    case markdown, text, image, audio, video, pdf, document, model, other
    package init(_ path: String, inferType: Bool = true) {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "mdx", "markdown", "mdown", "mkd", "markdn": self = .markdown
        case "svg", "svgz", "webp", "tif", "tiff", "bmp", "heic", "heif", "avif", "jxl", "gif", "png", "jpg", "jpeg",
            "ico", "icns", "raw", "dng", "psd":
            self = .image
        case "m4a", "mp3", "wav", "aiff", "aif", "alac", "flac", "ogg", "aac", "caf", "opus", "m4b": self = .audio
        case "mov", "mp4", "webm", "avi", "mkv", "mpg", "mpeg", "m4v", "3gp": self = .video
        case "pdf": self = .pdf
        case "rtf", "rtfd", "docx", "doc", "odt", "pages", "key", "ppt", "pptx", "xlsx", "xls", "numbers", "epub":
            self = .document
        case "stl", "obj": self = .model
        case "py", "js", "jsx", "ts", "tsx", "json", "toml", "yaml", "yml", "sql", "go", "swift", "rs", "xml", "css",
            "sh", "cpp", "cs", "htm", "html", "txt", "tex", "csv", "tsv", "log", "plist", "conf", "ini", "env", "lua",
            "rb", "kt", "dart", "java", "bash", "zsh", "scss", "vue", "svelte", "php", "c", "h", "hpp", "r", "m", "mm",
            "cjs", "mjs", "jsonl", "ipynb", "ex", "jl", "vim":
            self = .text
        default:
            if inferType, let type = UTType(filenameExtension: ext) {
                if type.conforms(to: .image) {
                    self = .image
                } else if type.conforms(to: .audio) {
                    self = .audio
                } else if type.conforms(to: .movie) {
                    self = .video
                } else if type.conforms(to: .text) {
                    self = .text
                } else {
                    self = .other
                }
            } else {
                self = .other
            }
        }
    }
    package var symbol: String {
        switch self {
        case .markdown: return "doc.text"
        case .text: return "chevron.left.forwardslash.chevron.right"
        case .image: return "photo"
        case .audio: return "waveform"
        case .video: return "film"
        case .model: return "cube"
        case .pdf: return "doc.richtext"
        case .document: return "doc"
        case .other: return "doc"
        }
    }
    package var editable: Bool { self == .markdown || self == .text }
}

// Rust serializes its single writer. Each call uses its own read connection.
// Closures on the dispatch queues retain this object, including during switches.
package final class Vault: @unchecked Sendable {
    package let root: URL
    package let id: String
    private let handle: OpaquePointer
    private let scope: FileScope?
    package let indexing = DispatchQueue(label: "Zirconia.index", qos: .utility)
    package let resolving = DispatchQueue(label: "Zirconia.embeds", qos: .userInitiated)
    // Every search opens its own SQLite reader. A new text query can run
    // alongside a superseded one. Quick Open and links never wait for either.
    package let searching = Vault.readers("search", count: 2)
    package let searchingNames = Vault.readers("names", count: 1)
    private static func readers(_ name: String, count: Int) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = "Zirconia." + name
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = count
        return queue
    }
    package init(root: URL, cache: URL, scope: FileScope? = nil) throws {
        self.scope = scope
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        if let scope, scope.url.standardizedFileURL.resolvingSymlinksInPath().path != self.root.path {
            throw AppError("The selected folder does not match this notebook.")
        }
        id = SHA256.hash(data: Data(self.root.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let db = cache.appendingPathComponent("v1-\(id).sqlite")
        let path = self.root.path
        func open() throws -> OpaquePointer {
            var error: UnsafeMutablePointer<CChar>?
            guard let ptr = z_open(path, db.path, &error) else { throw coreError(error) }
            return ptr
        }
        handle = try scope?.reading(open) ?? open()
    }
    deinit { z_close(handle) }
    package func cancel() { z_cancel(handle) }
    package func url(_ path: String) -> URL { path.isEmpty ? root : root.appendingPathComponent(path) }
    package func relative(_ file: URL) -> String? {
        let path = file.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = root.path == "/" ? "/" : root.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }
    /// For a case-only rename on APFS the destination still resolves to
    /// the existing spelling. Allow only that same file in its original parent.
    package func validDestination(_ path: String, from source: String) -> Bool {
        guard let resolved = relative(url(path)) else { return false }
        return resolved == path
            || (resolved == source && source.parentPath == path.parentPath
                && source.caseInsensitiveCompare(path) == .orderedSame)
    }
    private func reading<T>(_ operation: () throws -> T) throws -> T {
        if let scope { return try scope.reading(operation) }
        return try operation()
    }
    package func entries(in directory: String, order: FileOrder = FileOrder()) throws -> [Entry] {
        let options = String(decoding: try JSONEncoder().encode(order), as: UTF8.self)
        return try reading { try core("list", directory, options, vault: handle) }
    }
    package func status() throws -> IndexState { try core("progress", vault: handle) }
    @discardableResult package func scan() throws -> IndexState {
        try reading { try core("scan", vault: handle) }
    }
    package func refresh(_ paths: [String]) throws {
        let needsScan: Bool = try reading { try core("refresh", "", encodeJSON(paths), vault: handle) }
        if needsScan { try scan() }
    }
    package func search(_ query: String, scope: SearchScope = .all, limit: Int = 100) throws -> [Entry] {
        try core(scope.rawValue, query, String(limit), vault: handle)
    }
    package func candidates(_ options: [String: Any]) throws -> FileCandidates {
        try core("candidates", "", encodeJSON(options), vault: handle)
    }
    package func resolve(_ target: String, from source: String) -> String? {
        try? reading { try core("resolve", source, target, vault: handle) as String? }
    }
    package func destination(_ target: String, from source: String) -> (path: String?, url: URL?) {
        if !MediaTarget(target).isRemote, !target.lowercased().hasPrefix("mailto:"),
            let path = resolve(target, from: source)
        {
            return (path, nil)
        }
        return (nil, MediaTarget.externalURL(target))
    }
    package func backlinks(_ path: String) throws -> [Entry] { try core("backlinks", path, vault: handle) }
}

/// Borrow interleaved XYZ positions and normals only for the duration of the upload.
package func withModelVertices<T>(at url: URL, _ upload: (UnsafeRawBufferPointer, Int) throws -> T) throws -> T {
    var error: UnsafeMutablePointer<CChar>?
    let mesh = z_model(url.path, &error)
    defer { z_model_free(mesh) }
    guard let vertices = mesh.vertices else { throw coreError(error) }
    let bytes = UnsafeRawBufferPointer(start: vertices, count: mesh.count * 6 * MemoryLayout<Float>.stride)
    return try upload(bytes, mesh.count)
}
