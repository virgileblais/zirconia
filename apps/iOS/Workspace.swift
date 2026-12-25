import SwiftUI
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

enum Panel: Identifiable {
    case tabs, search, settings, info, font
    case color(Bool)
    case link(Bool)
    case callout, customize, replaceFolder
    var id: String { String(describing: self) }
    var isLarge: Bool {
        switch self {
        case .replaceFolder, .customize, .font, .callout: return true
        default: return false
        }
    }
}

@MainActor @Observable final class Workspace {
    var tabs = [NoteTab]()
    var active: NoteTab?
    var error: String?
    var booting = true
    var compact: NavigationSplitViewColumn = .detail
    var visibility = NavigationSplitViewVisibility.automatic
    var panel: Panel?
    var sheetLocked = false
    var folderFilter = ""
    func searchFolder(_ at: String = "") {
        folderFilter = at.isEmpty ? "" : FolderQuery.mask(for: at)
        panel = .replaceFolder
    }
    var importTypes: [UTType] = [.folder]
    var importing = false
    var pickingAttachments = false
    var editingBlock: Block?
    func pickAttachments() {
        pickingAttachments = true
        importTypes = [.data]
        importing = true
    }
    var expanded = Set<String>()
    var collapsed = Set<String>()
    private var started = false
    private var request = UUID()
    var book: Notebook? { active?.book }

    func start(_ location: Location?) async {
        guard !started else { return }
        started = true
        let initial = location ?? Location.recent
        await restore(initial)
        if active == nil && initial.bookmark != nil {
            await restore(Location())
        }
        booting = false
    }

    func restore(_ location: Location) async {
        do {
            let scope = try await DispatchQueue.documents.perform {
                if let data = location.bookmark { return try FileScope(bookmark: data) }
                return try Location.local()
            }
            try await install(scope: scope, location: location)
        } catch { self.error = error.localizedDescription }
    }

    func openURL(_ url: URL) {
        guard url.isFileURL else { return }
        started = true
        let scope = FileScope(url)
        Task {
            defer { booting = false }
            do {
                let single = try await DispatchQueue.documents.perform {
                    try scope.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true
                }
                try await install(
                    scope: scope,
                    location: Location(
                        bookmark: try scope.bookmark(), single: single,
                        path: single ? scope.url.lastPathComponent : ""))
            } catch { self.error = error.localizedDescription }
        }
    }

    private func install(scope: FileScope, location: Location) async throws {
        let token = UUID()
        request = token
        let previous = active
        if let previous, !(await previous.save()) { return }
        let book = try await Notebook.obtain(scope: scope, single: location.single, local: location.bookmark == nil)
        let tab = makeTab(in: book)
        let path = location.single ? scope.url.lastPathComponent : location.path
        if !path.isEmpty, let url = try? book.url(path), FileManager.default.fileExists(atPath: url.path) {
            await tab.open(path)
        }
        guard request == token, previous === active, previous?.dirty != true else { return }
        if let previous, let index = tabs.firstIndex(where: { $0 === previous }) {
            tabs[index] = tab
        } else {
            tabs.append(tab)
        }
        activate(tab)
        if location.newNote { await createNote() }
    }

    private func makeTab(in book: Notebook) -> NoteTab {
        let tab = NoteTab(book)
        tab.remember = { [weak self, weak tab] in
            if let tab, self?.active === tab { tab.location.remember() }
        }
        return tab
    }

    func activate(_ tab: NoteTab) {
        if active?.book !== tab.book {
            expanded.removeAll()
            collapsed.removeAll()
        }
        if let old = active, old !== tab { Task { await old.save() } }
        active = tab
        tab.remember?()
        compact = tab.path.isEmpty ? .sidebar : .detail
        tab.checkExternal()
    }

    func newTab() {
        guard let book else { return }
        let tab = makeTab(in: book)
        tabs.append(tab)
        activate(tab)
    }

    func close(_ tab: NoteTab) async {
        guard await tab.save(), let index = tabs.firstIndex(where: { $0 === tab }) else {
            activate(tab)
            return
        }
        tabs.remove(at: index)
        if tabs.isEmpty {
            let empty = makeTab(in: tab.book)
            tabs = [empty]
            activate(empty)
        } else if active === tab {
            activate(tabs[min(index, tabs.count - 1)])
        }
    }

    func flush() {
        let work = tabs.filter(\.dirty)
        guard !work.isEmpty else { return }
        let token = UIApplication.shared.beginBackgroundTask(withName: "Save notes")
        Task {
            defer { if token != .invalid { UIApplication.shared.endBackgroundTask(token) } }
            for tab in work { await tab.save() }
        }
    }

    func choose(folder: Bool) {
        pickingAttachments = false
        importTypes = folder ? [.folder] : [.data]
        importing = true
    }

    func showFiles(_ folder: String? = nil) {
        var parent = folder ?? active?.path.parentPath ?? ""
        while !parent.isEmpty && parent != "/" {
            expanded.insert(parent)
            parent = parent.parentPath
        }
        visibility = .all
        compact = .sidebar
    }

    func open(_ entry: Entry, newTab: Bool = false, target: MediaTarget = MediaTarget("")) {
        if entry.directory {
            if expanded.contains(entry.path) {
                expanded.remove(entry.path)
            } else {
                collapsed.removeAll()
                expanded.insert(entry.path)
            }
            return
        }
        if newTab { self.newTab() }
        guard let tab = active else { return }
        panel = nil
        compact = .detail
        Task {
            await tab.open(entry.path, target: target)
            if !entry.target.isEmpty, let buffer = tab.buffer {
                let match = buffer.source.ns.range(
                    of: entry.target, options: [.caseInsensitive, .diacriticInsensitive])
                if match.location != NSNotFound { tab.select(match) }
            }
        }
    }

    func follow(_ target: String) {
        guard let tab = active else { return }
        let media = MediaTarget(target)
        if media.file.isEmpty {
            open(Entry(path: tab.path), target: media)
            return
        }
        let source = tab.path
        Task {
            if let vault = tab.book.vault,
                let path = try? await vault.resolving.perform({ vault.destination(target, from: source).path })
            {
                if active === tab { open(Entry(path: path), target: media) }
            } else if let url = MediaTarget.externalURL(target) {
                await UIApplication.shared.open(url)
            } else {
                error = "No file matches “\(target)” in this folder."
            }
        }
    }

    func createNote(in folder: String = "") async {
        guard let tab = active else { return }
        guard let vault = tab.book.vault else {
            choose(folder: true)
            return
        }
        guard await tab.save() else { return }
        do {
            let path = try await DispatchQueue.documents.perform {
                let url = vault.url(folder)
                guard folder.isEmpty || vault.relative(url) == folder,
                    let parent = FileTarget(url: url, directory: true), parent.isCurrent
                else { throw StorageIssue.missing }
                var i = 1
                while FileManager.default.fileExists(atPath: url.appendingPathComponent("untitled-\(i).md").path) {
                    i += 1
                }
                let name = try publishItem("untitled-\(i).md", in: parent) { try Data("# ".utf8).write(to: $0) }
                return folder.ns.appendingPathComponent(name)
            }
            panel = nil
            compact = .detail
            tab.book.refresh([path])
            await tab.open(path, selection: NSRange(location: 2, length: 0), edit: true)
        } catch { self.error = error.localizedDescription }
    }
}
