import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

@main
struct ZirconiaApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    var body: some Scene {
        WindowGroup(for: Location.self) { location in
            WindowView(origin: location.wrappedValue)
        }
    }
}

extension View {
    @ViewBuilder fileprivate func panelSize(_ panel: Panel) -> some View {
        if panel.handlesDismissal { self.presentationSizing(.page) } else { self }
    }
}
struct WindowView: View {
    let origin: Location?
    @Environment(\.scenePhase) private var phase
    @State private var space = Workspace()
    @AppStorage("appearance") private var appearance = 0
    @AppStorage("pointSize") private var pointSize = 17.0
    @State private var zoomedSize: Double?
    @Environment(\.horizontalSizeClass) private var size

    // Zoom is local to the window and never changes the preference in Settings.
    private func zoom(_ step: Double) {
        guard let tab = space.active else { return }
        if let target = tab.previewFocus.selected {
            target.magnify(step == 0 ? 0 : pow(1.25, step))
        } else if tab.isEditor {
            let size = (zoomedSize ?? pointSize) + step
            zoomedSize = step == 0 ? nil : min(34, max(12, size))
        }
    }

    @ViewBuilder private var detail: some View {
        if let tab = space.active {
            DocumentView(space: space, tab: tab, points: zoomedSize ?? pointSize, zoom: zoom).id(tab.id)
        } else if space.booting {
            ProgressView("Opening notebook…")
        } else {
            Welcome(space: space)
        }
    }

    private var navigation: some View {
        Group {
            if size == .compact {
                NavigationStack {
                    Sidebar(space: space)
                        .navigationDestination(
                            isPresented: Binding(
                                get: { space.compact == .detail },
                                set: { space.compact = $0 ? .detail : .sidebar }
                            )
                        ) { detail }
                }
            } else {
                NavigationSplitView(columnVisibility: $space.visibility) {
                    Sidebar(space: space).navigationSplitViewColumnWidth(min: 258, ideal: 302, max: 440)
                } detail: {
                    detail
                }
            }
        }
        .background(
            NotebookCommands(space: space, zoom: zoom)
                .frame(width: 0, height: 0)
        )
        .onChange(of: pointSize) { zoomedSize = nil }
        .onChange(of: size, initial: true) { _, value in space.narrow = value == .compact }
        .tint(.accentColor)
        .preferredColorScheme(appearance == 1 ? .light : appearance == 2 ? .dark : nil)
    }

    private var notebook: some View {
        navigation
            .task { await space.start(origin) }
            .onChange(of: space.booting ? nil : space.homeAction, initial: true) {
                space.performHomeAction()
            }
            .onOpenURL { space.openURL($0) }
            .modifier(ItemDialogs(space: space, files: space.files))
            .onChange(of: phase) { _, phase in if phase != .active { space.flush() } }
            .fileImporter(
                isPresented: $space.importing, allowedContentTypes: space.importTypes,
                allowsMultipleSelection: space.pickingAttachments
            ) { outcome in
                do {
                    let list = try outcome.get()
                    if space.pickingAttachments {
                        space.active?.attach(list.map(IncomingAttachment.file))
                    } else if let url = list.first {
                        space.openURL(url)
                    }
                } catch {
                    space.error = error.localizedDescription
                }
            }
    }

    @ViewBuilder private func content(for panel: Panel) -> some View {
        switch panel {
        case .trash:
            if let book = space.book, let vault = book.vault { TrashList(book: book, vault: vault) }
        case .move:
            if let group = space.files.move { DestinationList(space: space, bundle: group) }
        case .icon:
            if let book = space.book, let item = space.files.icon {
                IconPicker(space: space, book: book, item: item)
            }
        case .replaceFolder:
            if let book = space.book, let vault = book.vault {
                FolderReplace(space: space, book: book, vault: vault)
            }
        case .customize: CustomizeBar()
        case .link(let embed):
            if let tab = space.active { LinkPicker(space: space, tab: tab, embed: embed) }
        case .color(let highlight):
            if let b = space.active?.buffer { InkPicker(space: space, buffer: b, highlight: highlight) }
        case .font:
            if let b = space.active?.buffer { FontList(space: space, buffer: b) }
        case .table(let grid): TableEditor(space: space, grid: grid)
        case .embed:
            if let b = space.active?.buffer, let block = space.editingBlock {
                EmbedEditor(space: space, buffer: b, block: block)
            }
        case .diagram:
            if let b = space.active?.buffer, let block = space.editingBlock {
                DiagramEditor(space: space, buffer: b, block: block)
            }
        case .callout:
            if let b = space.active?.buffer {
                CalloutPicker(space: space, buffer: b, block: space.editingBlock)
            }
        case .tabs: TabList(space: space)
        case .settings: Preferences()
        case .search: QuickOpen(space: space)
        case .info:
            if let tab = space.active { FileInfo(space: space, tab: tab) }
        }
    }

    private func sheet(for panel: Panel) -> some View {
        NavigationStack {
            content(for: panel)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !panel.handlesDismissal {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") {
                                if space.active?.finishProperty() != false { space.panel = nil }
                            }.disabled(space.sheetLocked)
                        }
                    }
                }
        }
        .presentationDetents(panel.isLarge ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .panelSize(panel)
    }

    private func dismissPanel() {
        space.editingBlock = nil
        // A sheet's text field can still own focus when the commands
        // are registered. Restore the reader after dismissal finishes.
        if let tab = space.active, tab.editOnOpen, let focus = tab.focus {
            tab.editOnOpen = false
            focus(true)
        } else {
            space.commands?.focusReader()
        }
    }

    private var showingError: Binding<Bool> {
        Binding(
            get: { space.error != nil || space.active?.error != nil },
            set: { visible in
                if !visible {
                    space.error = nil
                    space.active?.error = nil
                }
            })
    }

    var body: some View {
        notebook
            .sheet(item: $space.panel, onDismiss: dismissPanel) { panel in
                sheet(for: panel)
            }
            .alert("Zirconia", isPresented: showingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(space.error ?? space.active?.error ?? "")
            }
    }
}

struct Welcome: View {
    let space: Workspace
    var body: some View {
        ContentUnavailableView {
            Image("Gem").resizable().frame(width: 82, height: 82)
            Text("Zirconia").font(.title.bold())
        } description: {
            Text(
                space.book?.vault != nil
                    ? "Choose a file or start a new note." : "Open a folder to browse and link notes.")
        } actions: {
            if space.book?.vault != nil {
                Button("New Note", systemImage: "square.and.pencil") { Task { await space.createNote() } }
                    .buttonStyle(.glassProminent).controlSize(.large)
            }
            Button("Open Folder", systemImage: "folder") { space.choose(folder: true) }.buttonStyle(.glass)
            Button("Open File", systemImage: "doc") { space.choose(folder: false) }.buttonStyle(.glass)
        }
    }
}

struct DocumentView: View {
    let space: Workspace
    @Bindable var tab: NoteTab
    let points: Double
    let zoom: (Double) -> Void
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multiple
    @Environment(\.horizontalSizeClass) private var size

    private var titleMenu: some View {
        Menu {
            if !tab.path.isEmpty {
                Button("File Details", systemImage: "info.circle") { space.panel = .info }
                if tab.book.vault != nil {
                    ItemMenu(space: space, entry: Entry(path: tab.path), tree: false)
                    Button("Show in Files", systemImage: "folder") {
                        space.showFiles()
                    }
                    let pinned = tab.book.favorites.contains(tab.path)
                    Button(
                        pinned ? "Remove from Favorites" : "Add to Favorites",
                        systemImage: pinned ? "star.slash" : "star"
                    ) {
                        tab.book.toggleFavorite(tab.path)
                    }
                }
                if let url = tab.url { ShareLink(item: url) }
            }
            OpenMenu(space: space)
        } label: {
            HStack(spacing: 5) {
                Text(tab.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                Image(systemName: "chevron.down.circle.fill").font(.caption).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }.frame(maxWidth: 340).foregroundStyle(Color(uiColor: .ink))
        }
        .tint(Color(uiColor: .ink)).accessibilityLabel(tab.title).accessibilityIdentifier("document.menu")
    }

    @ViewBuilder private var editorCommands: some View {
        Menu("Find", systemImage: "magnifyingglass") {
            Button("Find in Note", systemImage: "doc.text.magnifyingglass") {
                tab.find.start(tab, replace: false)
            }
            Button("Find and Replace", systemImage: "arrow.triangle.2.circlepath") {
                tab.find.start(tab, replace: true)
            }.accessibilityIdentifier("find.open")
            if tab.book.vault != nil {
                Button("Replace in Folder", systemImage: "folder") { space.searchFolder() }
                    .accessibilityIdentifier("batch.open")
            }
        }.accessibilityIdentifier("find.menu")
        ControlGroup {
            Button("Undo", systemImage: "arrow.uturn.backward") { space.undo() }.disabled(
                !tab.hasUndo)
            Button("Redo", systemImage: "arrow.uturn.forward") { space.undo(redo: true) }.disabled(
                !tab.hasRedo)
        }
        if let buffer = tab.buffer, buffer.markdown {
            Menu("Format", systemImage: "textformat") { FormatMenu(space: space, buffer: buffer) }
            Menu("Links", systemImage: "link") {
                Button("Follow Link", systemImage: "arrow.up.right") { space.followAtCursor() }
                Button("Copy Link to Selection", systemImage: "link") { tab.copyLink() }
                Button("Copy Block Link", systemImage: "link.badge.plus") { tab.copyLink(block: true) }
            }
            Menu("Sections", systemImage: "list.bullet.indent") {
                Button("Toggle Section") { tab.fold() }
                Button("Fold All") { tab.fold(true) }
                Button("Unfold All") { tab.fold(false) }
            }
        } else {
            Button("Copy Link to Selection", systemImage: "link") { tab.copyLink() }
        }
        if size == .regular {
            Toggle("Full Width", systemImage: "arrow.left.and.right", isOn: $tab.wide)
        }
    }

    private var moreMenu: some View {
        Menu {
            if tab.buffer != nil && (tab.kind == .markdown || tab.path.supportsSourcePreview) {
                Picker(
                    "View",
                    selection: Binding(
                        get: { tab.raw }, set: { value in if tab.finishProperty() { tab.raw = value } }
                    )
                ) {
                    Label("Live", systemImage: "text.page").tag(false)
                    Label("Raw", systemImage: "chevron.left.forwardslash.chevron.right").tag(true)
                }.disabled(tab.buffer?.large == true && tab.kind.editable)
            }
            if !tab.isEditor {
                if tab.hasUndo { Button("Undo", systemImage: "arrow.uturn.backward") { space.undo() } }
                if tab.hasRedo { Button("Redo", systemImage: "arrow.uturn.forward") { space.undo(redo: true) } }
            }
            if tab.isEditor {
                editorCommands
            }
            if tab.canZoom {
                ControlGroup {
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom(-1) }
                    Button("Reset Zoom", systemImage: "arrow.counterclockwise") { zoom(0) }
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom(1) }
                }
            }
            if !tab.path.isEmpty {
                Button("File Details", systemImage: "info.circle") { space.panel = .info }
                if let url = tab.url { ShareLink(item: url) }
            }
            Section {
                Button("New Tab", systemImage: "plus.square.on.square") { space.newTab() }
                if multiple {
                    Button("New Window", systemImage: "macwindow.badge.plus") {
                        space.presentWindow(open: openWindow)
                    }
                    if space.tabs.count > 1 {
                        Button("Move Tab to New Window", systemImage: "rectangle.portrait.and.arrow.forward") {
                            space.presentWindow(open: openWindow, move: true)
                        }
                    }
                }
                OpenMenu(space: space)
                Button("Settings", systemImage: "gearshape") { space.panel = .settings }
            }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("document.more")
    }

    var body: some View {
        Group {
            if tab.isEditor, let buffer = tab.buffer {
                LiveDocument(space: space, tab: tab, buffer: buffer, points: points).id(ObjectIdentifier(buffer))
            } else if let url = tab.url {
                MediaPreview(url: url, path: tab.path, target: tab.target, focus: tab.previewFocus).id(url)
            } else {
                Welcome(space: space)
            }
        }
        .background {
            if tab.isEditor { Color(uiColor: .page).ignoresSafeArea() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if tab.find.visible {
                FindBar(tab: tab, session: tab.find)
            } else if tab.editing, let buffer = tab.buffer, buffer.markdown {
                FormattingBar(space: space, tab: tab, buffer: buffer)
            }
        }
        .navigationTitle(tab.title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                titleMenu
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if tab.editing {
                    Button("Done", systemImage: "checkmark") { tab.focus?(false) }
                        .accessibilityIdentifier("writing.done")
                }
                moreMenu
            }
            if !tab.editing && !tab.find.visible {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Back", systemImage: "chevron.backward") { Task { await tab.navigate(back: true) } }
                        .accessibilityIdentifier("history.back").disabled(!tab.history.canNavigate(back: true))
                    Button("Forward", systemImage: "chevron.forward") { Task { await tab.navigate(back: false) } }
                        .accessibilityIdentifier("history.forward").disabled(!tab.history.canNavigate(back: false))
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("Quick Open", systemImage: "magnifyingglass") { space.panel = .search }
                        .disabled(tab.book.vault == nil).accessibilityIdentifier("quick.open")
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Tabs", systemImage: "square.on.square") { space.panel = .tabs }.accessibilityIdentifier(
                        "tabs")
                    Button("New Note", systemImage: "square.and.pencil") { Task { await space.createNote() } }
                        .accessibilityIdentifier("new.note")
                }
            }
        }
        .overlay(alignment: .top) { if tab.busy { ProgressView().padding(10).glassEffect() } }
        .safeAreaInset(edge: .top) {
            if tab.conflict && tab.kept {
                Button("Unsaved changes · Review", systemImage: "exclamationmark.triangle") { tab.kept = false }
                    .buttonStyle(.glass)
            }
        }
        .alert("File changed on disk", isPresented: Binding(get: { tab.conflict && !tab.kept }, set: { _ in })) {
            Button("Keep Editing", role: .cancel) { tab.kept = true }
            Button("Reload from Disk") { Task { await tab.open(tab.path, reload: true) } }
            Button("Replace on Disk", role: .destructive) { Task { await tab.save(overwrite: true) } }
        } message: {
            Text(
                "Keep editing to review your work. Reload discards your edits. Replace writes your version over the file."
            )
        }
    }
}

struct OpenMenu: View {
    let space: Workspace
    var body: some View {
        Button("Open Folder", systemImage: "folder") { space.choose(folder: true) }
        Button("Open File", systemImage: "doc") { space.choose(folder: false) }
        if space.book?.local != true {
            Button("On My Device", systemImage: "internaldrive") { Task { await space.restore(Location()) } }
        }
    }
}

struct TabList: View {
    let space: Workspace
    var body: some View {
        List {
            ForEach(Array(space.tabs.enumerated()), id: \.element.id) { index, tab in
                HStack {
                    Button {
                        space.activate(tab)
                        space.panel = nil
                    } label: {
                        HStack {
                            Image(systemName: tab === space.active ? "checkmark.circle.fill" : tab.kind.symbol)
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading) {
                                Text(tab.title).lineLimit(1)
                                Text(tab.book.title).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if tab.dirty { Circle().fill(.orange).frame(width: 8, height: 8) }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tab.\(index)")
                    .accessibilityAddTraits(tab === space.active ? .isSelected : [])
                    Button("Close Tab", systemImage: "xmark") { Task { await space.close(tab) } }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
        }
        .navigationTitle("Tabs")
        .toolbar {
            Button("New Tab", systemImage: "plus") {
                space.panel = nil
                space.newTab()
            }
        }
    }
}

struct Preferences: View {
    @AppStorage("appearance") var appearance = 0
    @AppStorage("pointSize") var pointSize = 17.0
    @AppStorage("confirmTrash") var confirmTrash = false
    @AppStorage(UserDefaults.muteInvalidActionsKey) private var muteInvalidActions = false
    var body: some View {
        Form {
            Section("Reading") {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag(0)
                    Text("Light").tag(1)
                    Text("Dark").tag(2)
                }
                Stepper("Text Size · \(Int(pointSize))", value: $pointSize, in: 13...28)
                Text("The quick brown fox jumps over the lazy dog.").font(.system(size: pointSize))
            }
            Section("Actions") {
                Toggle("Ask Before Moving to Trash", isOn: $confirmTrash)
                Toggle(
                    "Play a sound for invalid actions",
                    isOn: Binding(
                        get: { !muteInvalidActions }, set: { muteInvalidActions = !$0 }
                    )
                )
                .accessibilityIdentifier("settings.invalidActionSound")
            }
        }.navigationTitle("Settings")
    }
}
