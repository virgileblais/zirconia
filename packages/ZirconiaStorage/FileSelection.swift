import Foundation
import ZirconiaCore
import ZirconiaShared

package struct FileMove {
    package init(item: Entry, destination: String) {
        self.item = item
        self.destination = destination
    }

    package let item: Entry
    package let destination: String
}

/// A visible range may include a folder and some of its children. Perform
/// file operations only on the outermost entries, in their displayed order.
package struct FileSelection {
    package let items: [Entry]
    private let roots: Set<String>

    package init(_ entries: [Entry]) {
        let paths = Set(entries.map(\.path))
        var seen = Set<String>()
        items = entries.filter {
            !$0.path.isEmpty && Self.root(of: $0.path.parentPath, in: paths) == nil && seen.insert($0.path).inserted
        }
        roots = seen
    }

    package func root(of path: String) -> String? { Self.root(of: path, in: roots) }

    package func moves(into folder: String) -> [FileMove]? {
        guard root(of: folder) == nil else { return nil }
        var destinations = Set<String>()
        var moves = [FileMove]()
        for item in items where item.path.parentPath != folder {
            let path = folder.ns.appendingPathComponent(item.name)
            guard destinations.insert(path).inserted else { return nil }
            moves.append(FileMove(item: item, destination: path))
        }
        return moves.isEmpty ? nil : moves
    }

    private static func root(of path: String, in paths: Set<String>) -> String? {
        var candidate = path
        while !candidate.isEmpty && candidate != "/" {
            if paths.contains(candidate) { return candidate }
            candidate = candidate.parentPath
        }
        return nil
    }
}
