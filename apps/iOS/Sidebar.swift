import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

struct Sidebar: View {
    @Bindable var space: Workspace
    @State private var query = ""
    var body: some View {
        let key = TreeQuery(space)
        ScrollViewReader { scroll in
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
                            VisibleFolders(space: space, book: book)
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
            .background(SelectionModifiers(files: space.files).frame(width: 0, height: 0))
            .task(id: key) {
                guard let book = space.book, let vault = book.vault else { return }
                await space.files.listing.load(key, book: book, vault: vault)
            }
            // Scroll when the list has installed the new row identities.
            // A cached page can finish loading before the next layout pass.
            .onChange(of: space.files.listing.current?.request) { _, request in
                if let path = request?.reveal, request == space.files.request {
                    scroll.scrollTo(path, anchor: .center)
                }
            }
        }
        .modifier(FolderDrop(space: space, path: ""))
        .navigationTitle(space.files.selecting ? "\(space.files.selected.count) Selected" : "Files")
        .searchable(text: $query, isPresented: $space.searchPresented, prompt: "Search folder")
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
                if let book = space.book, book.vault != nil { FolderControls(space: space, book: book) }
            }
            if space.files.selecting {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Cut", systemImage: "scissors") { space.copyFiles(space.files.selection, cut: true) }
                    Button("Copy", systemImage: "doc.on.doc") { space.copyFiles(space.files.selection, cut: false) }
                    DuplicateItemsButton(space: space, items: space.files.selection)
                    Button("Move", systemImage: "folder") { space.chooseMove(space.files.selection) }
                    Button("Move to Trash", systemImage: "trash", role: .destructive) {
                        space.requestTrash(space.files.selection)
                    }
                }
            } else {
                ToolbarItem(placement: .bottomBar) {
                    Button("Tabs", systemImage: "square.on.square") { space.panel = .tabs }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("New Folder", systemImage: "folder.badge.plus") { space.files.name(nil) }.disabled(
                        space.book?.vault == nil)
                    Button("New Note", systemImage: "square.and.pencil") { Task { await space.createNote() } }
                }
            }
        }
    }
}

struct TreeRow: View {
    let space: Workspace
    let entry: Entry
    let depth: Int
    @State private var hover = FolderHover()
    var highlighted: Bool { !entry.directory && space.active?.path == entry.path }
    var body: some View {
        Button {
            space.files.activate(entry, in: space)
        } label: {
            HStack(spacing: 9) {
                if space.files.selecting {
                    Image(systemName: space.files.selected[entry.path] == nil ? "circle" : "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
                Image(systemName: entry.directory ? "chevron.right" : "circle")
                    .font(.caption2.bold()).rotationEffect(.degrees(space.expanded.contains(entry.path) ? 90 : 0))
                    .foregroundStyle(.tertiary).opacity(entry.directory ? 1 : 0).frame(width: 8)
                FileSymbol(entry: entry, mark: space.book?.marks[entry.path])
                    .foregroundStyle(entry.directory || highlighted ? Color.accentColor : Color.secondary)
                    .frame(width: 22)
                Text(entry.title).foregroundStyle(highlighted ? Color.accentColor : Color.primary).lineLimit(1)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        TapGesture(count: 2).onEnded { space.files.name(entry) }
                            .exclusively(before: TapGesture().onEnded { space.files.activate(entry, in: space) }),
                        isEnabled: !space.files.selecting)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(min(9, depth)) * 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("row." + entry.path)
        .listRowBackground(
            hover.token != nil
                ? Color.accentColor.opacity(0.20) : highlighted ? Color.accentColor.opacity(0.11) : Color.clear
        )
        .background { FileDrag(space: space, entry: entry, hover: hover).allowsHitTesting(false) }
        .opacity(hover.dim ? 0.2 : 1)
        .contextMenu { ItemMenu(space: space, entry: entry) }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !entry.directory {
                Button("Open in New Tab", systemImage: "plus.square.on.square") { space.open(entry, newTab: true) }
                    .tint(.accentColor)
            }
            Button("Rename", systemImage: "pencil") { space.files.name(entry) }.tint(.indigo)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Move to Trash", systemImage: "trash", role: .destructive) { space.requestTrash([entry]) }
            Button("Move", systemImage: "folder") { space.chooseMove([entry]) }
        }
        .onDisappear { hover.cancel() }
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
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let detail = Color.primary.opacity(contrast == .increased ? 0.86 : 0.68)
        Section {
            if lookup.rows.isEmpty { Text(lookup.message).foregroundStyle(detail) }
            ForEach(lookup.rows, id: \.path) { entry in
                Button {
                    space.open(entry)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(.body).foregroundStyle(.primary).lineLimit(1)
                            if !entry.path.parentPath.isEmpty {
                                Text(entry.path.parentPath).foregroundStyle(detail).lineLimit(1).font(.caption)
                            }
                            if !entry.snippet.isEmpty {
                                Text(entry.snippet).lineLimit(2).font(.subheadline).foregroundStyle(detail)
                            }
                        }
                    } icon: {
                        Image(systemName: FileKind(entry.path).symbol).foregroundStyle(Color.accentColor)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("result." + entry.path)
            }
        } header: {
            Text(query.isEmpty ? "Recent" : "Results").foregroundStyle(detail)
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
    private var parents: [String] {
        guard tab.book.vault != nil else { return [] }
        var folders = [String]()
        var path = tab.path.parentPath
        while !path.isEmpty && path != "/" {
            folders.append(path)
            path = path.parentPath
        }
        return folders.reversed()
    }
    var body: some View {
        List {
            Section {
                if parents.isEmpty {
                    Text(tab.path).textSelection(.enabled)
                } else {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(parents, id: \.self) { path in
                                Button {
                                    space.panel = nil
                                    space.showFiles(path)
                                } label: {
                                    Label((path as NSString).lastPathComponent, systemImage: "folder")
                                }.buttonStyle(.borderless).accessibilityIdentifier("parent." + path)
                                Image(systemName: "chevron.right").font(.caption2.bold())
                                    .foregroundStyle(.tertiary).accessibilityHidden(true)
                            }
                            Text((tab.path as NSString).lastPathComponent).textSelection(.enabled)
                        }.frame(minHeight: 36)
                    }.scrollIndicators(.hidden)
                        .contextMenu {
                            Button("Copy Path", systemImage: "doc.on.doc") { UIPasteboard.general.string = tab.path }
                        }
                }
                if let buffer = tab.buffer {
                    let location = buffer.positions.position(buffer.sourceSelection.location)
                    LabeledContent("Position", value: "Line \(location.line), column \(location.column)")
                    LabeledContent("Characters", value: buffer.source.units.formatted())
                }
            }
            if let buffer = tab.buffer {
                let md = buffer.commandModel
                if let header = tab.properties {
                    Section("Properties") {
                        PropertyRows(tab: tab, header: header)
                        Button("Edit Source", systemImage: "pencil") {
                            guard tab.finishProperty(), let first = tab.properties?.fields.first else { return }
                            space.panel = nil
                            tab.raw = true
                            tab.select(first.range)
                            tab.editOnOpen = true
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
        .interactiveDismissDisabled(tab.propertyDraft != nil)
        .task(id: tab.path) {
            if let vault = tab.book.vault {
                let path = tab.path
                backlinks = (try? await vault.resolving.perform { try vault.backlinks(path) }) ?? []
            }
        }
    }
}
