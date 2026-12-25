import AppKit
import CryptoKit
import UniformTypeIdentifiers

struct AppError: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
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

protocol SourceInterval {
    var start: Int { get }
    var end: Int { get }
}

extension SourceInterval {
    var range: NSRange { NSRange(location: start, length: end - start) }
}

struct Span: Decodable, SourceInterval {
    var start, end: Int
    var kind, arg: String
}

struct Block: Decodable, SourceInterval {
    var start, end: Int
    var kind, target, label, icon, color: String
    var width, height: Int
}

struct Heading: Decodable, SourceInterval {
    var start, body, end, level: Int
    var title: String
}

struct NoteLink: Decodable, SourceInterval {
    var start, end: Int
    var target, label: String
    var embed: Bool
}

struct Property: Decodable, SourceInterval {
    var complex: Bool
    var key, value: String
    var start, end: Int
}

struct Markdown: Decodable {
    var title: String?
    var spans: [Span] = []
    var blocks: [Block] = []
    var headings: [Heading] = []
    var links: [NoteLink] = []
    var fields: [Property] = []

    static func parse(_ text: String) throws -> Markdown { try core("parse", text) }
    static func firstTitle(_ text: String) -> String? { try? core("title", text) as String? }

    static func filename(for title: String, extension suffix: String) -> String? {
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

struct Sheet: Decodable {
    struct Rule: Decodable { let col: Int }
    let source: String
    let headers, alignment, rowTitles: [String]
    let rows, values, colors: [[String]]
    let rules: [Rule]
    static func read(_ text: String, action: [String: Any] = [:]) throws -> Sheet {
        try core("sheet", text, encodeJSON(action))
    }
}

enum SearchScope: String {
    case all = "search"
    case names, contents
}

struct Entry: Decodable {
    var path: String
    var directory = false
    var snippet = ""
    var target = ""
    var time: Int64?
    var name: String { (path as NSString).lastPathComponent }
    var title: String { FileKind(path) == .markdown && !directory ? (name as NSString).deletingPathExtension : name }
}

struct FileOrder: Codable, Equatable {
    enum Key: String, Codable, CaseIterable {
        case name, type, modified, created
        var title: String {
            switch self {
            case .name: return "Name"
            case .type: return "File Type"
            case .modified: return "Date Modified"
            case .created: return "Date Created"
            }
        }
        var isDate: Bool { self == .modified || self == .created }
    }
    var key: Key = .name
    var descending = false
}

struct FileCandidates: Decodable {
    let paths: [String]
    let next: String?
    let deferred, oversized: Int
}

struct IndexState: Decodable {
    let busy: Bool
    let visited, indexed, failed, deferred, total: Int
}

enum FileKind: String {
    case markdown, text, image, audio, video, pdf, document, model, other
    init(_ path: String, inferType: Bool = true) {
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
    var symbol: String {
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
    var editable: Bool { self == .markdown || self == .text }
}

// Rust serializes its single writer. Each call uses its own read connection.
// Closures on the dispatch queues retain this object, including during switches.
final class Vault: @unchecked Sendable {
    let root: URL
    let id: String
    private let handle: OpaquePointer
    let indexing = DispatchQueue(label: "Zirconia.index", qos: .utility)
    let resolving = DispatchQueue(label: "Zirconia.embeds", qos: .userInitiated)
    // Every search opens its own SQLite reader. A new text query can run
    // alongside a superseded one. Quick Open and links never wait for either.
    let searching = Vault.readers("search", count: 2)
    let searchingNames = Vault.readers("names", count: 1)
    private static func readers(_ name: String, count: Int) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = "Zirconia." + name
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = count
        return queue
    }
    init(root: URL, cache: URL) throws {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        id = SHA256.hash(data: Data(self.root.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let db = cache.appendingPathComponent("v1-\(id).sqlite")
        var error: UnsafeMutablePointer<CChar>?
        guard let ptr = z_open(self.root.path, db.path, &error) else { throw coreError(error) }
        handle = ptr
    }
    deinit { z_close(handle) }
    func cancel() { z_cancel(handle) }
    func url(_ path: String) -> URL { path.isEmpty ? root : root.appendingPathComponent(path) }
    func relative(_ file: URL) -> String? {
        let path = file.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = root.path == "/" ? "/" : root.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }
    /// For a case-only rename on APFS the destination still resolves to
    /// the existing spelling. Allow only that same file in its original parent.
    func validDestination(_ path: String, from source: String) -> Bool {
        guard let resolved = relative(url(path)) else { return false }
        return resolved == path
            || (resolved == source && source.parentPath == path.parentPath
                && source.caseInsensitiveCompare(path) == .orderedSame)
    }
    func entries(in directory: String, order: FileOrder = FileOrder()) throws -> [Entry] {
        let options = String(decoding: try JSONEncoder().encode(order), as: UTF8.self)
        return try core("list", directory, options, vault: handle)
    }
    func status() throws -> IndexState { try core("progress", vault: handle) }
    @discardableResult func scan() throws -> IndexState { try core("scan", vault: handle) }
    func refresh(_ paths: [String]) throws {
        let needsScan: Bool = try core("refresh", "", encodeJSON(paths), vault: handle)
        if needsScan { try scan() }
    }
    func search(_ query: String, scope: SearchScope = .all, limit: Int = 100) throws -> [Entry] {
        try core(scope.rawValue, query, String(limit), vault: handle)
    }
    func candidates(_ options: [String: Any]) throws -> FileCandidates {
        try core("candidates", "", encodeJSON(options), vault: handle)
    }
    func resolve(_ target: String, from source: String) -> String? {
        try? core("resolve", source, target, vault: handle) as String?
    }
    func destination(_ target: String, from source: String) -> (path: String?, url: URL?) {
        if !MediaTarget(target).isRemote, !target.lowercased().hasPrefix("mailto:"),
            let path = resolve(target, from: source)
        {
            return (path, nil)
        }
        return (nil, MediaTarget.externalURL(target))
    }
    func backlinks(_ path: String) throws -> [Entry] { try core("backlinks", path, vault: handle) }
}

extension NSRange {
    var end: Int { location + length }
    func clamped(to count: Int) -> NSRange {
        let a = min(max(location, 0), count)
        return NSRange(location: a, length: max(0, min(length, count - a)))
    }
    func includes(_ offset: Int) -> Bool { offset >= location && offset < end }
}

extension String {
    var ns: NSString { self as NSString }
    var units: Int { utf16.count }
    var ext: String { ns.pathExtension.lowercased() }
    // Keep ordinary names readable. Only escape characters that have structural
    // meaning in a wiki target or collide with percent decoding.
    var wikiComponent: String {
        var allowed = CharacterSet(charactersIn: "%#|[]").union(.controlCharacters).inverted
        allowed.remove(charactersIn: "\\")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
    var supportsSourcePreview: Bool { ["svg", "obj", "stl", "rtf"].contains(ext) }
    var parentPath: String { ns.deletingLastPathComponent }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func slice(_ range: NSRange) -> String { ns.substring(with: range.clamped(to: units)) }
    func replacing(_ range: NSRange, with text: String) -> String {
        ns.replacingCharacters(in: range.clamped(to: units), with: text)
    }
    func line(at offset: Int) -> NSRange {
        ns.lineRange(for: NSRange(location: min(max(offset, 0), units), length: 0))
    }
}
