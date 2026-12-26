import SwiftUI
import ZirconiaCore

struct TreeRequest: Equatable {
    let token = UUID()
    var reveal: String?
    var next: String?
    var previous: String?
}

struct TreeQuery: Equatable {
    let id: String?
    let order: FileOrder?
    let generation: Int
    let expanded: Set<String>
    let request: TreeRequest
    @MainActor init(_ space: Workspace) {
        id = space.book?.vault?.id
        order = space.book?.order
        generation = space.book?.generation ?? 0
        expanded = space.expanded
        request = space.files.request
    }
}

@MainActor @Observable final class SidebarRows {
    private(set) var snapshot = FolderTree()
    private(set) var current: TreeQuery?

    func load(_ query: TreeQuery, book: Notebook, vault: Vault) async {
        guard query != current, let order = query.order else { return }
        let all = query.id != current?.id || order != current?.order
        let update = query.generation != current?.generation
        let valid = current?.generation == query.generation - 1 && !book.changedFolders.isEmpty
        let prior = all ? FolderTree() : snapshot
        // A full scan or missed generation invalidates the directory
        // contents. Keep the user's page in each open folder.
        let invalid: Set<String>
        if !update || all {
            invalid = []
        } else {
            invalid = valid ? book.changedFolders : query.expanded.union([""])
        }
        let request = query.request == current?.request ? nil : query.request
        let result = try? await DispatchQueue.documents.perform { () -> FolderTree in
            var tree = prior
            tree.update(
                expanded: query.expanded, invalidate: invalid, reveal: request?.reveal,
                more: request?.next, previous: request?.previous
            ) { directory in
                try vault.entries(in: directory, order: order)
            }
            return tree
        }
        guard !Task.isCancelled, let result else { return }
        snapshot = result
        current = query
    }
}

struct VisibleFolders: View {
    let space: Workspace
    let book: Notebook
    var body: some View {
        let files = space.files
        if files.listing.current?.id != book.vault?.id {
            ProgressView().controlSize(.small)
        } else {
            ForEach(files.listing.snapshot.rows) { row in
                switch row.kind {
                case .item(let entry):
                    TreeRow(space: space, entry: entry, depth: row.depth).id(entry.path)
                case .message(let message):
                    Text(message).foregroundStyle(.secondary).padding(.leading, CGFloat(row.depth) * 16)
                case .previous:
                    Button("Show Previous") { files.request = TreeRequest(previous: row.parent) }
                case .next:
                    Button("Show More") { files.request = TreeRequest(next: row.parent) }
                        .onAppear { files.request = TreeRequest(next: row.parent) }
                }
            }
        }
    }
}

/// Observe pointer modifiers without competing with native List scrolling,
/// context menus, or drag and drop. A new touch always clears stale flags.
struct SelectionModifiers: UIViewRepresentable {
    let files: ItemActions
    func makeUIView(context: Context) -> Observer { Observer(files) }
    func updateUIView(_ view: Observer, context: Context) {}
    final class Observer: UIView {
        private let tracker: Tracker
        init(_ files: ItemActions) {
            tracker = Tracker(target: nil, action: nil)
            tracker.files = files
            super.init(frame: .zero)
            tracker.cancelsTouchesInView = false
            tracker.delaysTouchesEnded = false
        }
        required init?(coder: NSCoder) { nil }
        override func willMove(toWindow next: UIWindow?) {
            window?.removeGestureRecognizer(tracker)
            next?.addGestureRecognizer(tracker)
            super.willMove(toWindow: next)
        }
    }
    private final class Tracker: UIGestureRecognizer {
        weak var files: ItemActions?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            files?.modifiers = event.modifierFlags
            state = .failed
        }
    }
}

extension ItemActions {
    func selectRange(to item: Entry) {
        guard let anchor else {
            select(item)
            return
        }
        let entries = listing.snapshot.range(from: anchor, through: item.path)
        guard !entries.isEmpty else {
            select(item)
            return
        }
        selecting = true
        selected = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
    }
    func activate(_ item: Entry, in space: Workspace) {
        defer { modifiers = [] }
        if modifiers.contains(.shift) {
            selectRange(to: item)
        } else if selecting {
            select(item)
        } else {
            anchor = item.path
            space.open(item, newTab: modifiers.contains(.command))
        }
    }
}
