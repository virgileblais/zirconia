import SwiftUI
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaShared
import ZirconiaStorage

struct DuplicateItemsButton: View {
    let space: Workspace
    let items: [Entry]

    var body: some View {
        Button("Duplicate", systemImage: "plus.square.on.square") {
            Task { await space.duplicateFiles(items) }
        }.disabled(items.isEmpty || space.files.busy)
    }
}

struct ItemMenu: View {
    let space: Workspace
    let entry: Entry
    var tree = true

    var body: some View {
        let files = space.files
        if let book = space.book, let vault = book.vault {
            let group = tree && files.selected[entry.path] != nil ? files.selection : [entry]
            if tree {
                ControlGroup {
                    clipboard(group)
                    DuplicateItemsButton(space: space, items: group)
                    Button("Delete", systemImage: "trash", role: .destructive) { space.requestTrash(group) }
                }
            }
            if group.count == 1 {
                Section {
                    if entry.directory {
                        Button("New Note", systemImage: "square.and.pencil") {
                            Task { await space.createNote(in: entry.path) }
                        }
                        Button("New Folder", systemImage: "folder.badge.plus") { files.name(nil, in: entry.path) }
                        if files.canPaste(in: vault) {
                            Button("Paste", systemImage: "doc.on.clipboard") { space.pasteFiles(into: entry.path) }
                        }
                    } else if tree {
                        Button("Open in New Tab", systemImage: "plus.square.on.square") {
                            space.open(entry, newTab: true)
                        }
                        let pinned = book.favorites.contains(entry.path)
                        Button(pinned ? "Unfavorite" : "Favorite", systemImage: pinned ? "star.fill" : "star") {
                            book.toggleFavorite(entry.path)
                        }
                    }
                    Button("Rename", systemImage: "pencil") { files.name(entry) }
                    if !entry.directory {
                        Button("Copy File Link", systemImage: "link") {
                            UIPasteboard.general.string = "[[/\(entry.path.wikiComponent)]]"
                        }
                    }
                }
                Section {
                    if entry.directory {
                        Button("Find and Replace in Folder", systemImage: "text.magnifyingglass") {
                            space.searchFolder(entry.path)
                        }
                    } else if tree {
                        ShareLink(item: vault.url(entry.path))
                    }
                    changeIcon
                    if tree, files.selecting, files.anchor != nil {
                        Button("Select Through Here", systemImage: "rectangle.dashed") { files.selectRange(to: entry) }
                    } else if tree && !files.selecting {
                        Button("Select", systemImage: "checkmark.circle") { files.select(entry) }
                    }
                }
            }
            if !tree {
                Section {
                    clipboard(group)
                    DuplicateItemsButton(space: space, items: group)
                    Button("Move", systemImage: "folder") { space.chooseMove(group) }
                }
                Button("Move to Trash", systemImage: "trash", role: .destructive) { space.requestTrash(group) }
            }
        }
    }

    private var changeIcon: some View {
        Button("Change Icon", systemImage: "face.smiling") {
            space.files.icon = entry
            space.panel = .icon
        }
    }

    @ViewBuilder private func clipboard(_ group: [Entry]) -> some View {
        Button("Cut", systemImage: "scissors") { space.copyFiles(group, cut: true) }
        Button("Copy", systemImage: "doc.on.doc") { space.copyFiles(group, cut: false) }
    }
}

struct FolderControls: View {
    let space: Workspace
    let book: Notebook
    var body: some View {
        let files = space.files
        if files.selecting {
            Button("Done", systemImage: "checkmark") { files.clear() }
        } else {
            Menu {
                Button("Select", systemImage: "checkmark.circle") { files.selecting = true }
                Button("New Folder", systemImage: "folder.badge.plus") { files.name(nil) }
                if let vault = book.vault, files.canPaste(in: vault) {
                    Button("Paste", systemImage: "doc.on.clipboard") { space.pasteFiles(into: "") }
                }
                if space.active?.hasUndo == true {
                    Button("Undo", systemImage: "arrow.uturn.backward") { space.undo() }
                }
                if space.active?.hasRedo == true {
                    Button("Redo", systemImage: "arrow.uturn.forward") { space.undo(redo: true) }
                }
                Menu("Sort by \(book.order.key.title)", systemImage: "arrow.up.arrow.down") {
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
                Button("Find and Replace in Folder", systemImage: "text.magnifyingglass") { space.searchFolder() }
                Button("Notebook Trash", systemImage: "trash") { space.panel = .trash }
                Button("Refresh Index", systemImage: "arrow.clockwise") { book.refresh() }
            } label: {
                Label("File Options", systemImage: "ellipsis")
            }
            .accessibilityIdentifier("files.options")
        }
    }
}

struct DestinationList: View {
    let space: Workspace
    let bundle: FileBundle
    var path = ""
    @State private var entries = [Entry]()
    @State private var message: String?
    var body: some View {
        List {
            if let message { Text(message).foregroundStyle(.secondary) }
            ForEach(entries, id: \.path) { entry in
                NavigationLink {
                    DestinationList(space: space, bundle: bundle, path: entry.path)
                } label: {
                    Label(entry.name, systemImage: "folder")
                }
            }
        }.navigationTitle(path.isEmpty ? bundle.vault.root.lastPathComponent : path.ns.lastPathComponent)
            .safeAreaInset(edge: .bottom) {
                Button("Move Here", systemImage: "folder") { space.move(bundle, into: path) }
                    .buttonStyle(.glassProminent).controlSize(.large).padding()
                    .disabled(FileSelection(bundle.items).moves(into: path) == nil)
            }.task(id: path) {
                do {
                    let skipped = FileSelection(bundle.items)
                    entries = try await DispatchQueue.documents.perform {
                        try bundle.vault.entries(in: path).filter { $0.directory && skipped.root(of: $0.path) == nil }
                    }
                    if entries.isEmpty { message = "No subfolders" }
                } catch { message = error.localizedDescription }
            }
    }
}

struct ItemDialogs: ViewModifier {
    let space: Workspace
    @Bindable var files: ItemActions
    func body(content: Content) -> some View {
        content
            .alert(files.rename == nil ? "New Folder" : "Rename", isPresented: $files.naming) {
                TextField("Name", text: $files.name).autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("Cancel", role: .cancel) {}
                Button(files.rename == nil ? "Create" : "Rename") { space.finishNaming() }
                    .disabled(files.name.trimmed.isEmpty)
            }
            .alert(
                "Move to Trash?",
                isPresented: Binding(get: { files.pendingTrash != nil }, set: { if !$0 { files.pendingTrash = nil } }),
                presenting: files.pendingTrash
            ) { bundle in
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                Button("Move to Trash", role: .destructive) { space.trash(bundle) }
            } message: { bundle in
                Text(bundle.items.count == 1 ? bundle.items[0].name : "\(bundle.items.count) selected items")
            }
    }
}

struct ItemMark: Codable, Equatable {
    var symbol = ""
    var color = "crystal"
    var image: Data?
    var vector = false
}

struct FileSymbol: View {
    let entry: Entry
    var mark: ItemMark?
    var body: some View {
        let symbol = entry.directory ? "folder" : FileKind(entry.path).symbol
        Group {
            if let mark {
                if let data = mark.image {
                    if mark.vector {
                        VectorPicture(url: URL.temporaryDirectory, source: data).allowsHitTesting(false)
                    } else if let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                } else if mark.symbol.isEmpty || UIImage(systemName: mark.symbol) != nil {
                    Image(systemName: mark.symbol.isEmpty ? symbol : mark.symbol).foregroundStyle(
                        Color(uiColor: .named(mark.color)))
                } else {
                    Text(String(mark.symbol.prefix(1)))
                }
            } else {
                Image(systemName: symbol)
            }
        }.frame(width: 23, height: 23).accessibilityHidden(true)
    }
}

struct IconPicker: View {
    let space: Workspace
    let book: Notebook
    let item: Entry
    @State private var mark: ItemMark
    @State private var picking = false
    @State private var failure: String?
    static let symbols = [
        "doc.text", "folder", "bookmark", "globe", "pencil", "book", "lightbulb", "paperplane",
        "calendar", "note", "checkmark.seal", "clock", "flask", "graduationcap", "briefcase", "leaf", "heart", "house",
        "star", "cube",
        "building.columns", "tray", "bolt", "sparkles", "camera", "music.note", "photo", "cloud", "doc.plaintext",
        "person.2",
    ]
    init(space: Workspace, book: Notebook, item: Entry) {
        self.space = space
        self.book = book
        self.item = item
        _mark = State(initialValue: book.marks[item.path] ?? ItemMark())
    }
    var body: some View {
        Form {
            Section {
                HStack {
                    FileSymbol(entry: item, mark: mark)
                    TextField("SF Symbol or emoji", text: $mark.symbol)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: mark.symbol) { _, _ in mark.image = nil }
                }
                HStack {
                    ForEach(["crystal", "blue", "green", "orange", "pink", "purple"], id: \.self) { name in
                        Button {
                            mark.color = name
                        } label: {
                            Circle().fill(Color(uiColor: .named(name))).frame(height: 30)
                                .overlay {
                                    if mark.color == name { Image(systemName: "checkmark").foregroundStyle(.white) }
                                }
                        }.buttonStyle(.plain).accessibilityLabel(name)
                    }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                ForEach(Self.symbols, id: \.self) { name in
                    Button {
                        mark.symbol = name
                        mark.image = nil
                    } label: {
                        Image(systemName: name).frame(width: 38, height: 38)
                            .background(mark.symbol == name ? Color.accentColor.opacity(0.12) : .clear, in: Circle())
                    }.buttonStyle(.plain)
                }
            }.foregroundStyle(Color(uiColor: .named(mark.color)))
            Section {
                Button("Choose Image", systemImage: "photo") { picking = true }
                if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
                Button("Reset", systemImage: "arrow.counterclockwise") {
                    book.marks[item.path] = nil
                    space.panel = nil
                }
            }
        }.navigationTitle("Change Icon")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        book.marks[item.path] = mark
                        space.panel = nil
                    }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.image, .svg]) { result in
                do {
                    let scope = FileScope(try result.get())
                    defer { withExtendedLifetime(scope) {} }
                    if scope.url.path.ext == "svg" {
                        let data = try Data(contentsOf: scope.url, options: .mappedIfSafe)
                        guard data.count <= 256_000 else { throw AppError("Choose an SVG smaller than 256 KB.") }
                        mark.image = data
                        mark.vector = true
                    } else {
                        let options: [CFString: Any] = [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 120, kCGImageSourceCreateThumbnailWithTransform: true,
                        ]
                        guard let image = CGImageSourceCreateWithURL(scope.url as CFURL, nil),
                            let thumb = CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary)
                        else { throw AppError("This image could not be opened.") }
                        mark.image = UIImage(cgImage: thumb).pngData()
                        mark.vector = false
                    }
                    failure = nil
                } catch { failure = error.localizedDescription }
            }
    }
}
