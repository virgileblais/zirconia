import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

struct Sidebar: View {
    @Bindable var space: Workspace
    @State private var query = ""
    var body: some View {
        List {
            if let book = space.book, let vault = book.vault {
                if query.isEmpty {
                    if !book.favorites.isEmpty {
                        Section("Favorites") {
                            ForEach(book.favorites, id: \.self) { path in
                                TreeRow(space: space, entry: Entry(path: path), depth: 0)
                            }
                        }
                    }
                    Section {
                        Directory(space: space, book: book, vault: vault, parent: "", depth: 0)
                    } header: {
                        HStack {
                            Text(book.title).lineLimit(1)
                            Spacer()
                            if book.searching { ProgressView().controlSize(.mini) }
                            Button(
                                space.expanded.isEmpty ? "Restore Folders" : "Collapse Folders",
                                systemImage: space.expanded.isEmpty
                                    ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left"
                            ) {
                                if space.expanded.isEmpty {
                                    space.expanded = space.collapsed
                                    space.collapsed.removeAll()
                                } else {
                                    space.collapsed = space.expanded
                                    space.expanded.removeAll()
                                }
                            }.labelStyle(.iconOnly).disabled(space.expanded.isEmpty && space.collapsed.isEmpty)
                        }
                    } footer: {
                        if let message = book.indexError {
                            Text(message)
                        } else if let state = book.state {
                            Text(
                                book.searching
                                    ? "Indexing \(state.visited.formatted()) files…"
                                    : "\(state.total.formatted()) files indexed"
                            )
                            .font(.caption)
                        }
                    }
                } else {
                    Matches(space: space, vault: vault, query: query, quick: false)
                }
            } else {
                OpenMenu(space: space)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Files")
        .searchable(text: $query, prompt: "Search folder")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    OpenMenu(space: space)
                    Button("Settings", systemImage: "gearshape") { space.panel = .settings }
                } label: {
                    Image("Gem").resizable().frame(width: 32, height: 32)
                }.accessibilityLabel("Open").accessibilityIdentifier("files.open")
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let book = space.book, book.vault != nil {
                    Menu {
                        Section("Sort by") {
                            ForEach(FileOrder.Key.allCases, id: \.rawValue) { key in
                                Button {
                                    book.order = FileOrder(key: key, descending: key.isDate)
                                } label: {
                                    if key == book.order.key {
                                        Label(key.title, systemImage: "checkmark")
                                    } else {
                                        Text(key.title)
                                    }
                                }
                            }
                            Toggle(
                                "Descending", systemImage: "arrow.down",
                                isOn: Binding(get: { book.order.descending }, set: { book.order.descending = $0 }))
                        }
                        Button("Find and Replace in Folder", systemImage: "text.magnifyingglass") {
                            space.searchFolder()
                        }
                        Button("Refresh Index", systemImage: "arrow.clockwise") { book.refresh() }
                    } label: {
                        Label("File Options", systemImage: "arrow.up.arrow.down")
                    }
                }
            }
            ToolbarItem(placement: .bottomBar) {
                Button("Tabs", systemImage: "square.on.square") { space.panel = .tabs }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button("New Note", systemImage: "square.and.pencil") { Task { await space.createNote() } }
            }
        }
    }
}

private struct Listing: Equatable {
    let folder: URL
    let order: FileOrder
    let generation: Int
}

struct Directory: View {
    let space: Workspace
    let book: Notebook
    let vault: Vault
    let parent: String
    let depth: Int
    @State private var entries: [Entry]?
    @State private var limit = 180
    @State private var error: String?
    var body: some View {
        Group {
            if let entries {
                if entries.isEmpty {
                    Text("Empty folder").foregroundStyle(.secondary).padding(.leading, CGFloat(depth) * 16)
                }
                ForEach(entries.prefix(limit), id: \.path) { entry in
                    TreeRow(space: space, entry: entry, depth: depth)
                    if entry.directory && space.expanded.contains(entry.path) {
                        Directory(space: space, book: book, vault: vault, parent: entry.path, depth: depth + 1)
                    }
                }
                if entries.count > limit {
                    Button("Show More") { limit += 180 }
                        .onAppear { limit += 180 }
                }
            } else if let error {
                Text(error).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: Listing(folder: vault.url(parent), order: book.order, generation: book.generation)) {
            do {
                let order = book.order
                let batch = try await DispatchQueue.documents.perform { try vault.entries(in: parent, order: order) }
                guard !Task.isCancelled else { return }
                self.entries = batch
                error = nil
            } catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    entries = nil
                }
            }
        }
    }
}

struct TreeRow: View {
    let space: Workspace
    let entry: Entry
    let depth: Int
    var highlighted: Bool { !entry.directory && space.active?.path == entry.path }
    var body: some View {
        Button {
            space.open(entry)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: entry.directory ? "chevron.right" : "circle")
                    .font(.caption2.bold()).rotationEffect(.degrees(space.expanded.contains(entry.path) ? 90 : 0))
                    .foregroundStyle(.tertiary).opacity(entry.directory ? 1 : 0).frame(width: 8)
                Image(systemName: entry.directory ? "folder" : FileKind(entry.path).symbol)
                    .foregroundStyle(entry.directory || highlighted ? Color.accentColor : Color.secondary)
                    .frame(width: 22)
                Text(entry.title).foregroundStyle(highlighted ? Color.accentColor : Color.primary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(min(9, depth)) * 16)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("row." + entry.path)
        .listRowBackground(highlighted ? Color.accentColor.opacity(0.11) : Color.clear)
        .contextMenu {
            if entry.directory {
                Button("Find and Replace in Folder", systemImage: "text.magnifyingglass") {
                    space.searchFolder(entry.path)
                }
                Button("New Note", systemImage: "square.and.pencil") { Task { await space.createNote(in: entry.path) } }
            } else {
                Button("Open in New Tab", systemImage: "plus.square.on.square") { space.open(entry, newTab: true) }
                if let book = space.book, let vault = book.vault {
                    let pinned = book.favorites.contains(entry.path)
                    Button(
                        pinned ? "Remove from Favorites" : "Add to Favorites",
                        systemImage: pinned ? "star.slash" : "star"
                    ) {
                        book.toggleFavorite(entry.path)
                    }
                    ShareLink(item: vault.url(entry.path))
                }
            }
        }
    }
}

struct QuickOpen: View {
    let space: Workspace
    @State private var query = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("File, text, or #tag", text: $query).focused($focused).autocorrectionDisabled()
                    .textInputAutocapitalization(.never).submitLabel(.search)
                    .accessibilityIdentifier("quick.input")
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly)
                }
            }.padding(.horizontal, 15).frame(minHeight: 46).glassEffect().padding(.horizontal)
            if let vault = space.book?.vault {
                List {
                    Matches(space: space, vault: vault, query: query, quick: true)
                }.listStyle(.plain).scrollDismissesKeyboard(.interactively)
            }
        }.navigationTitle("Quick Open").onAppear { focused = true }
    }
}

@MainActor @Observable final class Lookup {
    let names = FileSearch()
    let text = FileSearch()
    var rows = [Entry]()
    var message = ""
    init() {
        names.onChange = { [weak self] in self?.collect() }
        text.onChange = names.onChange
    }
    func search(_ query: String, in vault: Vault, quick: Bool) {
        if quick && !query.isEmpty { names.search(query, vault: vault, scope: .names) } else { names.discard() }
        text.search(query, vault: vault, scope: quick && !query.isEmpty ? .contents : .all)
        collect()
    }
    private func collect() {
        var seen = Set<String>()
        rows = (names.matches + text.matches).filter { seen.insert($0.path).inserted }
        message = text.isPending || names.isPending ? "Searching…" : text.message
    }
}

struct Matches: View {
    let space: Workspace
    let vault: Vault
    let query: String
    let quick: Bool
    @State private var lookup = Lookup()
    var body: some View {
        Section(query.isEmpty ? "Recent" : "Results") {
            if lookup.rows.isEmpty { Text(lookup.message).foregroundStyle(.secondary) }
            ForEach(lookup.rows, id: \.path) { entry in
                Button {
                    space.open(entry)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(.body).foregroundStyle(.primary).lineLimit(1)
                            if !entry.path.parentPath.isEmpty {
                                Text(entry.path.parentPath).foregroundStyle(.secondary).lineLimit(1).font(.caption)
                            }
                            if !entry.snippet.isEmpty {
                                Text(entry.snippet).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: FileKind(entry.path).symbol).foregroundStyle(Color.accentColor)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("result." + entry.path)
            }
        }
        .onChange(of: query, initial: true) { _, q in lookup.search(q, in: vault, quick: quick) }
        .onChange(of: space.book?.searching) { _, busy in
            if busy == false {
                lookup.names.refresh()
                lookup.text.refresh()
            }
        }
    }
}

struct FileInfo: View {
    let space: Workspace
    let tab: NoteTab
    @State private var backlinks = [Entry]()
    var body: some View {
        List {
            Section {
                Text(tab.path).textSelection(.enabled)
                if let buffer = tab.buffer {
                    let location = buffer.positions.position(buffer.sourceSelection.location)
                    LabeledContent("Position", value: "Line \(location.line), column \(location.column)")
                    LabeledContent("Characters", value: buffer.source.units.formatted())
                }
            }
            if let buffer = tab.buffer {
                let md = buffer.commandModel
                if !md.fields.isEmpty {
                    Section("Properties") {
                        ForEach(md.fields, id: \.start) { field in
                            let item = FrontmatterItem(field, header: buffer.source.ns)
                            LabeledContent(item.key, value: item.value).textSelection(.enabled)
                        }
                        Button("Edit Source", systemImage: "pencil") {
                            space.panel = nil
                            tab.raw = true
                            tab.select(md.fields[0].range, edit: true)
                        }
                    }
                }
                if !md.headings.isEmpty {
                    Section("Outline") {
                        ForEach(md.headings, id: \.start) { h in
                            Button(h.title) {
                                space.panel = nil
                                tab.select(NSRange(location: h.start, length: 0))
                            }
                            .padding(.leading, CGFloat(h.level - 1) * 14)
                        }
                    }
                }
            }
            if !backlinks.isEmpty {
                Section("Backlinks") {
                    ForEach(backlinks, id: \.path) { link in Button(link.title) { space.open(link) } }
                }
            }
        }
        .navigationTitle("File Details")
        .task(id: tab.path) {
            if let vault = tab.book.vault {
                let path = tab.path
                backlinks = (try? await vault.resolving.perform { try vault.backlinks(path) }) ?? []
            }
        }
    }
}
