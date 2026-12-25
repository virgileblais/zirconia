import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

struct FolderReplace: View {
    let space: Workspace
    let book: Notebook
    let vault: Vault
    @State private var search = TextQuery(pattern: "")
    @State private var replacement = ""
    @State private var include: String
    @State private var exclude = ""
    @State private var pages = [""]
    @State private var result: FolderPreview?
    @State private var checked = Set<String>()
    @State private var written = [FolderChange]()
    @State private var issues = [String]()
    @State private var review = false
    @State private var progress: Progress?
    @State private var status = ""
    @State private var confirm = false
    @FocusState private var focused: Bool
    private var query: FolderQuery {
        FolderQuery(search: search, replacement: replacement, include: include, exclude: exclude)
    }
    init(space: Workspace, book: Notebook, vault: Vault) {
        self.space = space
        self.book = book
        self.vault = vault
        _include = State(initialValue: space.folderFilter)
    }
    var body: some View {
        Form {
            if !review {
                Section("Find in \(book.title)") {
                    TextField(search.mode.hint, text: $search.pattern).focused($focused)
                        .accessibilityIdentifier("batch.query")
                    TextField("Replace with", text: $replacement).accessibilityIdentifier("batch.replacement")
                    SearchOptions(query: $search)
                }
                Section("File filters") {
                    TextField("Include, e.g. *.md, *.mdx", text: $include)
                    TextField("Exclude, e.g. Archive/", text: $exclude)
                }
                Button("Preview Changes", systemImage: "doc.text.magnifyingglass") { preview() }
                    .disabled(search.pattern.isEmpty || progress != nil).accessibilityIdentifier("batch.preview")
            } else if let result {
                Section {
                    LabeledContent(search.pattern, value: replacement.isEmpty ? "Remove" : replacement)
                    Button("Edit Search", systemImage: "pencil") { reset() }
                    if !status.isEmpty { Text(status).font(.callout) }
                    if !written.isEmpty {
                        Button("Undo Changes", systemImage: "arrow.uturn.backward") { apply(undo: true) }
                            .accessibilityIdentifier("batch.undo")
                    }
                    if result.next != nil || pages.count > 1 {
                        HStack {
                            Button("Previous", systemImage: "chevron.left") {
                                pages.removeLast()
                                preview()
                            }.disabled(pages.count < 2)
                            Spacer()
                            Text("Page \(pages.count)").foregroundStyle(.secondary)
                            Spacer()
                            Button("Next", systemImage: "chevron.right") {
                                if let next = result.next {
                                    pages.append(next)
                                    preview()
                                }
                            }.disabled(result.next == nil)
                        }.buttonStyle(.borderless)
                    }
                }
                if !issues.isEmpty {
                    DisclosureGroup("\(issues.count) issues") {
                        ForEach(issues.indices, id: \.self) { Text(issues[$0]).font(.caption).textSelection(.enabled) }
                    }
                }
                Section {
                    if result.files.isEmpty { Text("No matches on this page.").foregroundStyle(.secondary) }
                    ForEach(result.files, id: \.path) { file in
                        FileReview(file: file, query: query, checked: $checked, locked: !status.isEmpty) { range in
                            space.panel = nil
                            space.compact = .detail
                            Task { await space.active?.open(file.path, selection: range) }
                        }
                    }
                } header: {
                    HStack {
                        Text("\(checked.count) of \(result.files.count) files")
                        Spacer()
                        if status.isEmpty {
                            Button(checked.isEmpty ? "Select All" : "Clear") {
                                checked = checked.isEmpty ? Set(result.files.filter(\.eligible).map(\.path)) : []
                            }
                        }
                    }
                }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled().scrollDismissesKeyboard(.interactively)
        .disabled(progress != nil)
        .navigationTitle("Find in Folder")
        .safeAreaInset(edge: .bottom) {
            if let progress {
                HStack {
                    ProgressView(progress).frame(maxWidth: 260)
                    if !space.sheetLocked { Button("Cancel") { progress.cancel() } }
                }.padding().glassEffect()
            } else if review && !checked.isEmpty && status.isEmpty {
                Button("Replace in \(checked.count) \(checked.count == 1 ? "File" : "Files")") { confirm = true }
                    .buttonStyle(.glassProminent).controlSize(.large).accessibilityIdentifier("batch.apply")
            }
        }
        .confirmationDialog("Apply the reviewed changes?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { apply(undo: false) }
        } message: {
            Text("This writes to your original files. You can undo these changes until you leave this page.")
        }
        .onAppear { focused = true }
        .onDisappear { progress?.cancel() }
        .interactiveDismissDisabled(space.sheetLocked)
    }

    private func reset() {
        result = nil
        pages = [""]
        review = false
        written.removeAll()
        issues.removeAll()
        status = ""
        checked.removeAll()
    }
    private func preview() {
        focused = false
        let request = query
        let start = pages.last ?? ""
        let work = Progress(totalUnitCount: -1)
        progress = work
        Task {
            defer { progress = nil }
            for tab in book.members where tab.dirty { await tab.save() }
            do {
                let next = try await vault.indexing.perform {
                    try request.preview(in: vault, after: start, progress: work)
                }
                guard !work.isCancelled else { return }
                issues = next.issues
                result = next
                review = true
                status = ""
                written = []
                checked = Set(next.files.filter(\.eligible).map(\.path))
            } catch {
                if !work.isCancelled {
                    space.panel = nil
                    space.error = error.localizedDescription
                }
            }
        }
    }

    private func apply(undo: Bool) {
        guard let result else { return }
        let changes = undo ? written : result.files.filter { checked.contains($0.path) && $0.eligible }
        let busy = Set(book.members.filter { $0.dirty || $0.conflict }.map(\.path))
        let work = Progress(totalUnitCount: Int64(changes.count))
        progress = work
        space.sheetLocked = true
        Task {
            defer {
                progress = nil
                space.sheetLocked = false
            }
            do {
                let outcome = try await DispatchQueue.documents.perform {
                    FolderPreview.write(changes, in: vault, undo: undo, busy: busy, progress: work)
                }
                issues += outcome.issues
                written = undo ? [] : outcome.files
                let count = outcome.files.count
                status = "\(undo ? "Restored" : "Updated") \(count) \(count == 1 ? "file" : "files")"
                checked = Set(outcome.files.map(\.path))
                if !checked.isEmpty { book.refresh(Array(checked)) }
            } catch { issues.append(error.localizedDescription) }
        }
    }
}

private struct FileReview: View {
    let file: FolderChange
    let query: FolderQuery
    @Binding var checked: Set<String>
    let locked: Bool
    let open: (NSRange) -> Void
    @State private var position = 0
    @State private var current: TextMatch?
    @State private var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if let current {
                    let text = file.original
                    let start = max(0, current.start - 60)
                    let before = text.slice(NSRange(location: start, length: current.start - start))
                    let after = text.slice(NSRange(location: current.end, length: 60))
                    let old = text.slice(current.range)
                    let new = current.replacement ?? ""
                    Text(
                        "\(Text(before).foregroundStyle(.secondary))\(Text(old).strikethrough().foregroundStyle(.red))\(Text(new).bold().foregroundStyle(.green))\(Text(after).foregroundStyle(.secondary))"
                    )
                    .font(.subheadline).lineLimit(7).textSelection(.enabled)
                    HStack {
                        Button("Previous", systemImage: "chevron.up") {
                            position = (position + file.count - 1) % file.count
                        }
                        Text("\(position+1) / \(file.count)").font(.caption.monospacedDigit())
                        Button("Next", systemImage: "chevron.down") { position = (position + 1) % file.count }
                        Spacer()
                        Button("Open", systemImage: "arrow.up.right.square") { open(current.range) }
                    }.buttonStyle(.borderless).labelStyle(.iconOnly)
                } else {
                    ProgressView()
                }
            }
        } label: {
            HStack {
                Button {
                    if !checked.insert(file.path).inserted { checked.remove(file.path) }
                } label: {
                    Image(systemName: checked.contains(file.path) ? "checkmark.circle.fill" : "circle")
                        .font(.title3).frame(minWidth: 32, minHeight: 40)
                }.buttonStyle(.borderless).disabled(!file.eligible || locked).accessibilityLabel("Include \(file.path)")
                Text(file.path).font(.callout).lineLimit(2).truncationMode(.middle)
                Spacer()
                Text(file.count.formatted()).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: expanded ? position : -1) {
            guard expanded else { return }
            let index = position
            let hit = try? await DispatchQueue.documents.perform {
                try query.search.match(in: file.original, index: index, replacing: query.replacement)
            }
            if !Task.isCancelled { current = hit }
        }
    }
}
