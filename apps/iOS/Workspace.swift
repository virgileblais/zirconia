import SwiftUI
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

enum Panel: Identifiable {
    case tabs, search, settings, info, font
    case table(GridSession)
    var handlesDismissal: Bool {
        if case .table = self { return true }
        return false
    }
    case color(Bool)
    case link(Bool)
    case callout, diagram, embed, customize, replaceFolder, move, icon, trash
    var id: String { String(describing: self) }
    var isLarge: Bool {
        switch self {
        case .table, .replaceFolder, .customize, .font, .callout, .diagram, .icon, .info, .settings: return true
        default: return false
        }
    }
}

@MainActor @Observable final class Workspace {
    @ObservationIgnored weak var commands: CommandView?
    let files = ItemActions()
    var tabs = [NoteTab]()
    var active: NoteTab?
    var error: String?
    var booting = true
    var homeAction: HomeAction?
    var narrow = true
    var searchPresented = false
    func toggleSidebar() {
        if narrow {
            if compact == .sidebar && active != nil { compact = .detail } else { showFiles() }
        } else {
            visibility = visibility == .detailOnly ? .all : .detailOnly
        }
    }
    var compact: NavigationSplitViewColumn = .detail
    var visibility = NavigationSplitViewVisibility.automatic
    var panel: Panel?
    var lastTextColor: String? = "#E04343"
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
        if let location, acceptWindow(location) {
            booting = false
            return
        }
        let initial = location ?? Location.recent
        let current = await restore(initial)
        if current && active == nil && initial.bookmark != nil {
            await restore(Location())
        }
        booting = false
    }

    @discardableResult func restore(_ location: Location) async -> Bool {
        let token = UUID()
        request = token
        do {
            let scope = try await DispatchQueue.documents.perform {
                if let data = location.bookmark { return try FileScope(bookmark: data) }
                return try Location.local()
            }
            try await install(scope: scope, location: location, token: token)
        } catch { if request == token { self.error = error.localizedDescription } }
        return request == token
    }

    func openURL(_ url: URL) {
        guard url.isFileURL else { return }
        started = true
        let scope = FileScope(url)
        let token = UUID()
        request = token
        Task {
            defer { if request == token { booting = false } }
            do {
                let location = try await DispatchQueue.documents.perform {
                    let single = try scope.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true
                    return Location(
                        bookmark: try scope.bookmark(), single: single,
                        path: single ? scope.url.lastPathComponent : "")
                }
                try await install(scope: scope, location: location, token: token)
            } catch { if request == token { self.error = error.localizedDescription } }
        }
    }

    private func install(scope: FileScope, location: Location, token: UUID) async throws {
        guard request == token else { return }
        let previous = active
        if let previous, !(await previous.save()) { return }
        let book = try await Notebook.obtain(scope: scope, single: location.single, local: location.bookmark == nil)
        guard request == token, previous === active else { return }
        let tab = makeTab(in: book)
        let path = location.single ? scope.url.lastPathComponent : location.path
        if !path.isEmpty {
            let exists = try await DispatchQueue.documents.perform {
                try FileManager.default.fileExists(atPath: book.url(path).path)
            }
            if exists { await tab.open(path, selection: location.caret) }
        }
        guard request == token, previous === active, previous?.dirty != true else { return }
        if let previous, let index = tabs.firstIndex(where: { $0 === previous }) {
            tabs[index] = tab
        } else {
            tabs.append(tab)
        }
        // Prepare the visible Markdown first. A concurrent cold scan can
        // otherwise make opening a note wait on parser setup at utility QoS.
        if UIApplication.shared.applicationState != .background { book.startMonitoring() }
        activate(tab)
        if location.newNote { await createNote() }
    }

    func makeTab(in book: Notebook) -> NoteTab {
        let tab = NoteTab(book)
        bind(tab)
        return tab
    }
    func bind(_ tab: NoteTab) {
        tab.remember = { [weak self, weak tab] in
            if let tab, self?.active === tab { tab.location.remember() }
        }
    }

    func activate(_ tab: NoteTab) {
        if active?.book !== tab.book {
            files.reset()
            expanded.removeAll()
            collapsed.removeAll()
        }
        let previous = active
        // Release the outgoing editor before installing the next tab's
        // commands. A compact navigation pop otherwise keeps the old text
        // view focused until the transition has finished.
        if previous !== tab { previous?.focus?(false) }
        active = tab
        tab.remember?()
        compact = tab.path.isEmpty ? .sidebar : .detail
        if let previous, previous !== tab, previous.dirty {
            // When two tabs share a file, read the new revision only after
            // the outgoing tab has finished its coordinated write.
            let sharedFile = previous.book === tab.book && previous.path == tab.path
            Task {
                await previous.save()
                if sharedFile { tab.checkExternal() }
            }
            if sharedFile { return }
        }
        tab.checkExternal()
    }

    func newTab() {
        guard let book else { return }
        let tab = makeTab(in: book)
        tabs.append(tab)
        activate(tab)
    }

    func close(_ tab: NoteTab) async {
        guard tab.finishProperty() else {
            activate(tab)
            return
        }
        let saved = await tab.save()
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        guard saved && !tab.dirty else {
            activate(tab)
            return
        }
        detach(at: index)
    }

    func flush() {
        for tab in tabs where tab.propertyDraft != nil { tab.finishProperty() }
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
        active?.focus?(false)
        if let path = folder ?? active?.path, !path.isEmpty {
            files.request = TreeRequest(reveal: path)
        }
        compact = .sidebar
        if !narrow { visibility = .all }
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
        if newTab, let source = active, source.path == entry.path, source.dirty {
            // Activating a blank tab starts an asynchronous save. Finish it first
            // so the new reader sees the last edit and any heading-based rename.
            let file = source.file
            Task {
                guard await source.save(), !source.dirty, active === source, source.file === file else { return }
                var saved = entry
                saved.path = source.path
                openFile(saved, newTab: true, target: target)
            }
            return
        }
        openFile(entry, newTab: newTab, target: target)
    }

    private func openFile(_ entry: Entry, newTab: Bool, target: MediaTarget) {
        if newTab { self.newTab() }
        guard let tab = active else { return }
        panel = nil
        Task {
            await tab.open(entry.path, target: target)
            guard active === tab, tab.path == entry.path else { return }
            // Present the loaded editor once. Pushing a blank destination
            // first can leave the iOS 26 toolbar outside the visible page.
            compact = .detail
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
                if active === tab, tab.path == source { open(Entry(path: path), target: media) }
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
            let item = try await DispatchQueue.documents.perform { try NotebookItems(vault).newNote(in: folder) }
            let path = item.path
            tab.record(item, data: Data("# ".utf8))
            panel = nil
            compact = .detail
            tab.book.refresh([path])
            await tab.open(path, selection: NSRange(location: 2, length: 0), edit: true)
        } catch { self.error = error.localizedDescription }
    }
}
