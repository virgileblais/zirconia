import Foundation
import ZirconiaShared

/// Build a snapshot off the main actor. One directory read feeds every visible
/// row and later pages. Keep only expanded directories and the root in memory.
package struct FolderTree {
    package struct Row: Identifiable {
        package enum Kind {
            case item(Entry)
            case previous, next
            case message(String)
        }
        package let kind: Kind
        package let parent: String
        package let depth: Int
        package var id: String {
            switch kind {
            case .item(let item): return item.path
            case .previous: return "\u{0}back/" + parent
            case .next: return "\u{0}more/" + parent
            case .message: return "\u{0}info/" + parent
            }
        }
    }
    private struct Page {
        let entries: [Entry]
        var lower = 0
        var upper = 0
    }

    private let pageSize: Int
    private var cache = [String: Page]()
    package private(set) var rows = [Row]()
    package init(pageSize: Int = 180) { self.pageSize = max(1, pageSize) }

    package mutating func update(
        expanded: Set<String>, invalidate: Set<String> = [],
        reveal: String? = nil, more: String? = nil, previous: String? = nil,
        load: (String) throws -> [Entry]
    ) {
        // Only reuse folders that are still visible. A collapsed ancestor
        // may hide a child that was invalidated while it was off screen.
        let prior = cache
        cache = [:]
        var parents = [String: String]()
        if var target = reveal, !target.isEmpty {
            while !target.isEmpty && target != "/" {
                let parent = target.parentPath
                if parent == target { break }
                parents[parent] = target
                target = parent
            }
        }
        rows.removeAll(keepingCapacity: true)
        // Expand iteratively to avoid a stack frame for every on-disk level.
        var pending: [Row] = []
        func work(_ folder: String, _ depth: Int) {
            func append(_ kind: Row.Kind) { pending.append(Row(kind: kind, parent: folder, depth: depth)) }
            var page: Page
            do {
                if let cached = prior[folder], !invalidate.contains(folder) {
                    page = cached
                } else {
                    let updated = try load(folder)
                    let old = prior[folder]
                    // A reveal near the end can leave a partial page. Keep
                    // its first row stable even when there is space above.
                    let start = old?.lower ?? 0
                    let lower = start < updated.count ? start : max(0, updated.count - pageSize)
                    page = Page(
                        entries: updated, lower: lower,
                        upper: min(updated.count, max(old?.upper ?? 0, lower + pageSize)))
                }
            } catch {
                append(.message(error.localizedDescription))
                return
            }
            let count = page.entries.count
            if page.upper == 0 { page.upper = min(pageSize, count) }
            if let target = parents[folder],
                let i = page.entries.firstIndex(where: { $0.path == target }),
                !(page.lower..<page.upper).contains(i)
            {
                page.lower = max(0, i - pageSize / 2)
                page.upper = min(count, page.lower + pageSize)
            }
            if folder == more { page.upper = min(count, page.upper + pageSize) }
            if folder == previous { page.lower = max(0, page.lower - pageSize) }
            cache[folder] = page
            if count == 0 {
                append(.message("Empty folder"))
                return
            }
            if page.upper < count { append(.next) }
            for entry in page.entries[page.lower..<page.upper].reversed() { append(.item(entry)) }
            if page.lower > 0 { append(.previous) }
        }
        work("", 0)
        while let row = pending.popLast() {
            rows.append(row)
            if case .item(let item) = row.kind, item.directory, expanded.contains(item.path) {
                work(item.path, row.depth + 1)
            }
        }
    }

    package func range(from first: String, through last: String) -> [Entry] {
        guard let a = rows.firstIndex(where: { $0.id == first }),
            let b = rows.firstIndex(where: { $0.id == last })
        else { return [] }
        return rows[min(a, b)...max(a, b)].compactMap { row in
            if case .item(let item) = row.kind { return item }
            return nil
        }
    }
}
