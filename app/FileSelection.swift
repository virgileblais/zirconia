import Foundation

/// A visible range may include a folder and some of its children. Perform
/// file operations only on the outermost entries, in their displayed order.
struct FileSelection {
    let items: [Entry]
    private let roots: Set<String>

    init(_ entries: [Entry]) {
        let paths = Set(entries.map(\.path))
        var seen = Set<String>()
        items = entries.filter {
            !$0.path.isEmpty && Self.root(of: $0.path.parentPath, in: paths) == nil && seen.insert($0.path).inserted
        }
        roots = seen
    }

    func root(of path: String) -> String? { Self.root(of: path, in: roots) }

    private static func root(of path: String, in paths: Set<String>) -> String? {
        var candidate = path
        while !candidate.isEmpty && candidate != "/" {
            if paths.contains(candidate) { return candidate }
            candidate = candidate.parentPath
        }
        return nil
    }
}
