import Foundation
import Observation
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

private struct Opened {
    let file: OpenFile?
    let input: PreparedSource?
    init(url: URL, kind: FileKind) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw StorageIssue.missing }
        guard kind.editable || url.path.supportsSourcePreview || kind == .other else {
            file = nil
            input = nil
            return
        }
        // Never read an enormous binary just to offer an optional Raw mode.
        if !kind.editable, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 16 * 1024 * 1024
        {
            file = nil
            input = nil
            return
        }
        do {
            let document = try OpenFile(url: url)
            file = document
            input = PreparedSource(document.decoded.content, markdown: kind == .markdown)
        } catch StorageIssue.invalidEncoding {
            file = nil
            input = nil
        }
    }
}

@MainActor @Observable final class NoteTab: Identifiable {
    let id = UUID()
    let suggestions = Suggestions()
    let previewFocus = PreviewFocus()
    @ObservationIgnored var aspects = [String: CGFloat]()
    func reportAspect(_ ratio: CGFloat, for block: Block) {
        guard ratio.isFinite, ratio > 0, block.height == 0, aspects[block.target] != ratio else { return }
        aspects[block.target] = ratio
        paint?(false)
    }
    var find = FindSession()
    var creations = CreationHistory()
    let book: Notebook
    var path = ""
    var file: OpenFile?
    var buffer: NoteBuffer?
    var target = MediaTarget("")
    var history = NavigationHistory()
    var raw = false
    var wide = false
    var dirty = false
    var conflict = false
    var kept = false
    var busy = false
    var error: String?
    var editOnOpen = false
    var editing = false
    var properties: PropertyHeader?
    var propertyDraft: PropertyDraft?
    var tableSizes = [Int: (source: String, sizing: TableSizing)]()
    var canUndo = false
    var canRedo = false
    var selected: NSRange = NSRange(location: 0, length: 0)
    @ObservationIgnored weak var editorView: WritingView?
    @ObservationIgnored var paint: ((_ scroll: Bool) -> Void)?
    @ObservationIgnored var focus: ((_ edit: Bool) -> Void)?
    @ObservationIgnored var activity: (() -> Void)?
    @ObservationIgnored var remember: (() -> Void)?
    @ObservationIgnored private var titleOnDisk: String?
    @ObservationIgnored private var parseJob: DispatchWorkItem?
    @ObservationIgnored private var autoSave: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Bool, Never>?
    @ObservationIgnored private var loading = UUID()
    @ObservationIgnored private var parser = DispatchQueue(label: "Zirconia.parse", qos: .userInitiated)
    var kind: FileKind { FileKind(path) }
    var url: URL? { path.isEmpty ? nil : book.vault?.url(path) ?? book.scope.url }
    var title: String { path.isEmpty ? "New Tab" : Entry(path: path).title }
    var isEditor: Bool { buffer != nil && (kind.editable || kind == .other || raw) }
    var canZoom: Bool { isEditor || kind == .image || kind == .model }
    var live: Bool { !raw && buffer?.markdown == true && buffer?.large == false }
    var visit: NavigationHistory.Visit { .init(path: path, selection: buffer?.sourceSelection) }
    var location: Location {
        Location(bookmark: book.local ? nil : try? book.scope.bookmark(), single: book.vault == nil, path: path)
    }

    init(_ book: Notebook) {
        self.book = book
        book.attach(self)
    }
    deinit {
        autoSave?.cancel()
        parseJob?.cancel()
    }

    func open(
        _ next: String, selection: NSRange? = nil, target: MediaTarget = MediaTarget(""), edit: Bool = false,
        record: Bool = true, reload: Bool = false
    ) async {
        let request = UUID()
        loading = request
        busy = true
        defer { if loading == request { busy = false } }
        if !reload, !path.isEmpty {
            guard finishProperty(), await save(), loading == request else { return }
        }
        if !reload && next == path && !path.isEmpty {
            self.target = target
            jump(selection, edit: edit)
            return
        }
        do {
            let oldRevision = buffer?.revision
            let result = try await DispatchQueue.documents.perform { [book] in
                try Opened(url: book.url(next), kind: FileKind(next))
            }
            guard request == loading else { return }
            if buffer?.revision != oldRevision {
                error = "Finish editing, then open the file again."
                return
            }
            if record && !reload { history.record(leaving: visit) }
            let oldRaw = raw && reload
            clear()
            path = next
            self.target = target
            file = result.file
            if let file = result.file, let prepared = result.input {
                let buffer = NoteBuffer(file.decoded.content, markdown: kind == .markdown, prepared: prepared)
                self.buffer = buffer
                refreshProperties()
                titleOnDisk = prepared.model.title
                raw = oldRaw || buffer.large && kind.editable
                buffer.changed = { [weak self] reveal, typing in self?.edited(reveal: reveal, typing: typing) }
            }
            editOnOpen = edit
            jump(selection, edit: edit)
            remember?()
        } catch {
            if request == loading { self.error = error.localizedDescription }
        }
    }

    func clear() {
        autoSave?.cancel()
        parseJob?.cancel()
        find = FindSession()
        suggestions.clear()
        buffer?.changed = nil
        buffer = nil
        properties = nil
        propertyDraft = nil
        file = nil
        path = ""
        aspects.removeAll()
        tableSizes.removeAll()
        previewFocus.selected = nil
        titleOnDisk = nil
        raw = false
        dirty = false
        conflict = false
        kept = false
        editing = false
        selected = NSRange(location: 0, length: 0)
        canUndo = false
        canRedo = false
        target = MediaTarget("")
        paint = nil
        editorView = nil
        focus = nil
        activity = nil
    }

    func jump(_ selection: NSRange?, edit: Bool = false) {
        guard let buffer else { return }
        let range =
            selection
            ?? (target.fragment.isEmpty
                ? nil : NoteAnchor(target.fragment).locate(in: buffer.source, model: buffer.commandModel))
        if let range { select(range, edit: edit) }
    }

    func select(_ selection: NSRange, edit: Bool = false) {
        guard let buffer else { return }
        let range = selection.clamped(to: buffer.source.units)
        for heading in buffer.commandModel.headings where heading.body <= range.location && range.location < heading.end
        {
            buffer.folded.remove(heading.start)
        }
        buffer.sourceSelection = range
        selected = range
        if focus == nil { editOnOpen = edit }
        focus?(edit)
        paint?(true)
    }

    func navigate(back: Bool) async {
        guard let vault = book.vault, await save() else { return }
        var trail = history
        guard
            let (destination, _) = trail.move(
                back: back, leaving: visit,
                resolve: { path in
                    let url = vault.url(path)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                })
        else {
            history = trail
            return
        }
        await open(destination.path, selection: destination.selection, record: false)
        if path == destination.path { history = trail }
    }

    private func edited(reveal: Bool, typing: Bool) {
        guard let buffer else { return }
        creations.discardRedo()
        if !dirty { dirty = true }
        if buffer.canUndo != canUndo { canUndo = buffer.canUndo }
        if buffer.canRedo != canRedo { canRedo = buffer.canRedo }
        parseJob?.cancel()
        if buffer.parsed != buffer.revision {
            let source = buffer.source
            let revision = buffer.revision
            let job = DispatchWorkItem { [weak self, weak buffer] in
                let model = (try? Markdown.parse(source)) ?? Markdown()
                DispatchQueue.main.async {
                    guard let self, let buffer, self.buffer === buffer, buffer.revision == revision else { return }
                    buffer.install(model, revision: revision)
                    self.refreshProperties()
                    self.paint?(false)
                }
            }
            parseJob = job
            parser.asyncAfter(deadline: .now() + (source.utf8.count > 64000 ? 0.22 : 0.075), execute: job)
        } else if !typing {
            refreshProperties()
            paint?(reveal)
        }
        autoSave?.cancel()
        autoSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            _ = await self?.save()
        }
    }

    @discardableResult func save(overwrite: Bool = false, updateName: Bool = true) async -> Bool {
        if let writing {
            guard await writing.value else { return false }
        }
        guard dirty, let file, let buffer else { return true }
        if conflict && !overwrite { return false }
        let operation = Task {
            defer { self.writing = nil }
            var replace = overwrite
            do {
                while self.buffer === buffer && self.dirty {
                    let old = buffer.revision
                    buffer.finishParsing()
                    if old != buffer.revision { self.paint?(false) }
                    let revision = buffer.revision
                    let value = buffer.source
                    let force = replace
                    let heading = try await DispatchQueue.documents.perform { () -> String? in
                        try file.save(value, overwrite: force)
                        return buffer.markdown ? Markdown.firstTitle(value) : nil
                    }
                    replace = false
                    guard self.buffer === buffer else { return false }
                    self.conflict = false
                    self.kept = false
                    if buffer.revision == revision {
                        if updateName {
                            await self.renameForHeading(heading, file: file)
                        } else {
                            // Saving a generated heading must preserve the exact
                            // filename, including spaces and capitalization.
                            self.titleOnDisk = heading
                        }
                        if buffer.revision == revision { self.dirty = false }
                    }
                    if let vault = self.book.vault { self.creations.saved(self.path, in: vault) }
                    self.book.schedule([self.path], contentsOnly: true)
                }
                return true
            } catch StorageIssue.conflict, StorageIssue.missing {
                self.conflict = true
                self.kept = false
            } catch { self.error = error.localizedDescription }
            return false
        }
        writing = operation
        return await operation.value
    }

    private func renameForHeading(_ title: String?, file: OpenFile) async {
        guard title != titleOnDisk, let vault = book.vault else { return }
        titleOnDisk = title
        guard let title, let name = Markdown.filename(for: title, extension: file.url.pathExtension) else { return }
        let from = path
        let destination = path.parentPath.ns.appendingPathComponent(name)
        guard from != destination, vault.validDestination(destination, from: from) else { return }
        do {
            try await DispatchQueue.documents.perform {
                try coordinatedMove(from: vault.url(from), to: vault.url(destination), matching: file)
            }
            book.moved(from, to: destination)
        } catch CocoaError.fileWriteFileExists {
            // A title collision leaves the name unchanged.
        } catch { self.error = error.localizedDescription }
    }

    func checkExternal() {
        guard let file, !busy, writing == nil, !conflict else { return }
        let checked = path
        file.checkExternalChange { [weak self] changed in
            guard let self, self.file === file, self.path == checked, changed, self.writing == nil, !self.busy else {
                return
            }
            if self.dirty || self.propertyDraft != nil {
                self.conflict = true
                return
            }
            if !FileManager.default.fileExists(atPath: file.url.path) {
                self.clear()
                return
            }
            Task {
                // A keystroke or tab navigation can land between the file
                // notification and this task. Only reload a still-clean note.
                guard self.file === file, self.path == checked, !self.busy, self.writing == nil else { return }
                guard !self.dirty, self.propertyDraft == nil else {
                    self.conflict = true
                    return
                }
                await self.open(checked, selection: self.buffer?.sourceSelection, reload: true)
            }
        }
    }
}

extension Notebook {
    func moved(_ path: String, to destination: String?) {
        guard let vault else { return }
        func update(_ value: String) -> String? {
            guard value == path || value.hasPrefix(path + "/") else { return value }
            return destination.map { $0 + value.dropFirst(path.count) }
        }
        favorites = favorites.compactMap(update)
        var revised = [String: ItemMark]()
        for (key, mark) in marks { if let path = update(key) { revised[path] = mark } }
        if revised != marks { marks = revised }
        for tab in members {
            tab.creations.updatePaths(update)
            if let visit = tab.history.update(tab.visit, paths: update) {
                if visit.path != tab.path {
                    tab.path = visit.path
                    tab.file?.retarget(vault.url(visit.path))
                    tab.remember?()
                }
            } else if tab.dirty {
                tab.conflict = true
            } else {
                tab.clear()
            }
        }
        schedule([path] + (destination.map { [$0] } ?? []))
    }
}
