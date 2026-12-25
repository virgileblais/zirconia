import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

/// The root controller belongs to a single UIWindow. Attach commands there
/// so reading, typing, and split-view browsing all have the same responder.
struct NotebookCommands: UIViewRepresentable {
    let space: Workspace
    let pointSize: Double
    @Binding var zoomedSize: Double?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var multiple

    func makeUIView(context: Context) -> CommandView {
        let view = CommandView(frame: .zero)
        view.workspace = space
        return view
    }

    func updateUIView(_ view: CommandView, context: Context) {
        var items = [CommandView.Item]()
        func bind(
            _ name: String, _ key: String, _ flags: UIKeyModifierFlags = .command,
            _ action: @escaping () -> Void
        ) {
            items.append(.init(title: name, input: key, flags: flags, action: action))
        }
        defer { view.set(items) }
        guard let tab = space.active, space.panel == nil, !space.importing, !space.files.naming,
            space.files.pendingTrash == nil, !tab.conflict || tab.kept
        else { return }
        let shift: UIKeyModifierFlags = [.command, .shift]
        let option: UIKeyModifierFlags = [.command, .alternate]
        let both: UIKeyModifierFlags = [.command, .alternate, .shift]
        bind("New Note", "n") { Task { await space.createNote() } }
        bind("New Tab", "t") { space.newTab() }
        if multiple {
            bind("New Window", "n", option) { space.presentWindow(open: openWindow) }
        }
        bind("Close Tab", "w") { Task { await space.close(tab) } }
        bind("Open Folder", "o") { space.choose(folder: true) }
        bind("Open File", "o", shift) { space.choose(folder: false) }
        bind("Settings", ",") { space.panel = .settings }
        bind("Toggle Sidebar", "s", option) { space.toggleSidebar() }
        bind("Previous Tab", "[", shift) { space.cycle(-1) }
        bind("Next Tab", "]", shift) { space.cycle(1) }
        bind("Back", "[") { Task { await tab.navigate(back: true) } }
        bind("Forward", "]") { Task { await tab.navigate(back: false) } }
        if tab.book.vault != nil {
            bind("Quick Open", "p") { space.panel = .search }
            bind("New Folder", "n", shift) { space.files.name(nil) }
            bind("Rename", "r") {
                if let item = space.files.selection.first {
                    space.files.name(item)
                } else if !tab.path.isEmpty {
                    space.files.name(Entry(path: tab.path))
                }
            }
            if !tab.path.isEmpty {
                bind("Toggle Favorite", "d") { tab.book.toggleFavorite(tab.path) }
            }
            bind("Search Folder", "f", shift) {
                space.showFiles()
                space.searchPresented = true
            }
            bind("Replace in Folder", "f", both) { space.searchFolder() }
            if space.files.selecting && !space.searchPresented && !tab.editing && !tab.find.visible {
                if space.files.selected.count == 1 {
                    bind("Rename Selected Item", UIKeyCommand.f2, []) {
                        if let item = space.files.selection.first { space.files.name(item) }
                    }
                }
                bind("Copy Files", "c") { space.copyFiles(space.files.selection, cut: false) }
                bind("Cut Files", "x") { space.copyFiles(space.files.selection, cut: true) }
                bind("Paste Files", "v") {
                    if let first = space.files.selection.first {
                        space.pasteFiles(into: first.directory ? first.path : first.path.parentPath)
                    } else {
                        space.pasteFiles(into: "")
                    }
                }
                bind("Move to Trash", "\u{8}", []) { space.requestTrash(space.files.selection) }
                bind("Clear Selection", UIKeyCommand.inputEscape, []) { space.files.clear() }
                return
            }
        }
        guard !space.searchPresented else { return }
        if tab.isEditor {
            bind("Find", "f") { tab.find.start(tab, replace: false) }
            bind("Find and Replace", "f", option) { tab.find.start(tab, replace: true) }
            bind("Next Match", "g") { tab.find.step(1, in: tab) }
            bind("Previous Match", "g", shift) { tab.find.step(-1, in: tab) }
            if tab.find.visible {
                bind("Close Find", UIKeyCommand.inputEscape, []) { tab.find.close(tab) }
                return
            }
        }
        // Let the text view own these while typing. Two priority key
        // commands for the same input can compete in the responder chain.
        if !tab.editing {
            bind("Undo", "z") { space.undo() }
            bind("Redo", "z", shift) { space.undo(redo: true) }
        }
        if tab.buffer != nil, tab.kind == .markdown || tab.path.supportsSourcePreview, tab.buffer?.large != true {
            bind("Live or Raw", "e", shift) { tab.raw.toggle() }
        }
        if tab.isEditor || tab.kind == .image || tab.kind == .model {
            // Zoom belongs to this window. Reset restores the reader's preferred
            // text size, or fits the image or model they most recently touched.
            func zoom(_ step: Double) {
                if let target = tab.previewFocus.selected {
                    target.magnify(step == 0 ? 0 : pow(1.25, step))
                } else if tab.isEditor {
                    let size = (zoomedSize ?? pointSize) + step
                    zoomedSize = step == 0 ? nil : min(34, max(12, size))
                }
            }
            bind("Zoom In", "=") { zoom(1) }
            bind("Zoom Out", "-") { zoom(-1) }
            bind("Reset Zoom", "0") { zoom(0) }
            bind("Fit Preview", UIKeyCommand.f6, []) { tab.previewFocus.selected?.magnify(0) }
        }
        guard tab.isEditor else { return }
        bind("Full Width", "w", [.control, .command]) { tab.wide.toggle() }
        bind("Copy Link to Selection", "c", option) { tab.copyLink() }
        guard tab.buffer?.markdown == true else { return }
        bind("Toggle Formatting Bar", "t", shift) {
            let prefs = UserDefaults.standard
            prefs.set(!(prefs.object(forKey: "formattingVisible") as? Bool ?? true), forKey: "formattingVisible")
        }
        if !tab.editing {
            bind("Bold", "b") { space.format(.bold) }
            bind("Italic", "i") { space.format(.italic) }
            bind("Inline Code", "e") { space.format(.code) }
        }
        bind("Strikethrough", "x", shift) { space.format(.strike) }
        bind("Highlight", "h", shift) { space.format(.highlight) }
        for level in 1...6 {
            bind("Heading \(level)", String(level)) { tab.buffer?.prefix(String(repeating: "#", count: level) + " ") }
        }
        bind("Paragraph", "0", option) { space.format(.text) }
        bind("Task List", "l", shift) { space.format(.list) }
        bind("Table", "t", option) { space.format(.table) }
        bind("Insert Link", "k") { space.panel = .link(false) }
        bind("Embed", "k", shift) { space.panel = .link(true) }
        bind("Follow Link", "\r") { space.followAtCursor() }
        bind("Toggle Section", UIKeyCommand.inputLeftArrow, option) { tab.fold() }
        bind("Fold All", UIKeyCommand.inputLeftArrow, both) { tab.fold(true) }
        bind("Unfold All", UIKeyCommand.inputRightArrow, both) { tab.fold(false) }
    }
}

final class CommandView: UIView {
    weak var workspace: Workspace?
    struct Item {
        let title: String
        let input: String
        let flags: UIKeyModifierFlags
        let action: () -> Void
    }
    static let windows = NSMapTable<UIWindow, CommandView>.weakToWeakObjects()
    override var canBecomeFirstResponder: Bool { !items.isEmpty }

    private weak var owner: UIViewController?
    private var registered = [UIKeyCommand]()
    private(set) var items = [Item]()
    func set(_ next: [Item]) {
        let changed = items.map(\.title) != next.map(\.title)
        items = next
        if changed || owner !== window?.rootViewController { register() }
    }
    override func willMove(toWindow next: UIWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: UIWindow.didBecomeKeyNotification, object: window)
            if Self.windows.object(forKey: window) === self { Self.windows.removeObject(forKey: window) }
        }
        uninstall()
        super.willMove(toWindow: next)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            Self.windows.setObject(self, forKey: window)
            NotificationCenter.default.addObserver(
                self, selector: #selector(becameKey(_:)), name: UIWindow.didBecomeKeyNotification, object: window)
            if let workspace {
                workspace.commands = self
                NotebookScene.attach(workspace, window: window)
            }
            register()
        }
    }
    private func uninstall() {
        for command in registered { owner?.removeKeyCommand(command) }
        registered.removeAll()
        owner = nil
    }
    private func register() {
        uninstall()
        guard let root = window?.rootViewController else { return }
        owner = root
        for item in items {
            let command = UIKeyCommand(
                title: item.title, image: nil, action: #selector(UIWindow.zirconiaAction(_:)),
                input: item.input, modifierFlags: item.flags, propertyList: item.title)
            command.wantsPriorityOverSystemBehavior = true
            root.addKeyCommand(command)
            registered.append(command)
        }
        // Let the editor and system text fields finish their focus changes.
        DispatchQueue.main.async { [weak self] in self?.focusReader() }
    }

    @objc private func becameKey(_ note: Notification) { focusReader() }

    func focusReader() {
        guard !items.isEmpty, !isFirstResponder, let window, window.isKeyWindow,
            owner?.presentedViewController == nil, let workspace,
            !workspace.searchPresented, workspace.active?.find.visible != true,
            workspace.active?.editing != true
        else { return }
        // A reader has no insertion caret. Give hardware shortcuts a
        // responder even before the first tap, without taking text focus.
        func focused(_ view: UIView) -> Bool {
            view.isFirstResponder || view.subviews.contains(where: focused)
        }
        if !window.subviews.contains(where: focused) { becomeFirstResponder() }
    }
}
extension UIWindow {
    @objc fileprivate func zirconiaAction(_ sender: UIKeyCommand) {
        guard let key = sender.propertyList as? String,
            let target = CommandView.windows.object(forKey: self)
        else { return }
        target.items.first { $0.title == key }?.action()
    }
}
