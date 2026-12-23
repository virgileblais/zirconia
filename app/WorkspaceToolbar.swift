import AppKit

final class ToolbarCommand: NSToolbarItem {
    var run: (() -> Void)?
    init(_ name: String, symbol: String, label: String, navigation: Bool = false) {
        super.init(itemIdentifier: .init("Zirconia." + name))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        self.label = label
        toolTip = label
        isNavigational = navigation
        autovalidates = false
        target = self
        action = #selector(runCommand)
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func runCommand() { run?() }
}

/// Navigation and mode switching use the window's native toolbar. The
/// formatting strip already has a glass surface and supplies its own view.
final class WorkspaceToolbar: NSObject, NSToolbarDelegate, NSMenuDelegate {
    let bar = NSToolbar(identifier: "Zirconia.Document")
    let back = ToolbarCommand("Back", symbol: "chevron.left", label: "Go back", navigation: true)
    let forward = ToolbarCommand("Forward", symbol: "chevron.right", label: "Go forward", navigation: true)
    let star = ToolbarCommand("Favorite", symbol: "star", label: "Add to Favorites")
    let actions = NSMenuToolbarItem(itemIdentifier: .init("Zirconia.Actions"))
    let formatting = NSToolbarItem(itemIdentifier: .init("Zirconia.Formatting"))
    let modeItem = NSToolbarItem(itemIdentifier: .init("Zirconia.Mode"))
    let mode = ModePicker()
    let strip = FormattingBar()
    var populateMenu: ((NSMenu) -> Void)?

    override init() {
        super.init()
        bar.displayMode = .iconOnly
        bar.allowsDisplayModeCustomization = false
        bar.delegate = self
        back.isEnabled = false
        forward.isEnabled = false
        star.isEnabled = false

        actions.label = "File Actions"
        actions.toolTip = actions.label
        actions.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: actions.label)
        actions.showsIndicator = false
        actions.menu = NSMenu()
        actions.menu.delegate = self

        formatting.label = "Formatting"
        formatting.view = strip
        formatting.isBordered = false
        formatting.autovalidates = false
        formatting.visibilityPriority = .high
        modeItem.label = "Editor Mode"
        modeItem.view = mode
        modeItem.autovalidates = false
        modeItem.visibilityPriority = .high
        modeItem.isHidden = true
        formatting.isHidden = true
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar, .sidebarTrackingSeparator, back.itemIdentifier, forward.itemIdentifier,
            .flexibleSpace, formatting.itemIdentifier, .flexibleSpace, modeItem.itemIdentifier,
            .space, star.itemIdentifier, actions.itemIdentifier,
        ]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        [back, forward, formatting, modeItem, star, actions].first { $0.itemIdentifier == id }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        populateMenu?(menu)
    }

    func fit(in window: NSWindow?, width: CGFloat, sidebarVisible: Bool) {
        // Keep navigation and document actions out of the overflow menu.
        // When collapsed, the window controls share the document's row.
        let controls: CGFloat = sidebarVisible ? 318 : 450
        let available = width - controls
        let title: NSWindow.TitleVisibility = available >= 720 ? .visible : .hidden
        if window?.titleVisibility != title { window?.titleVisibility = title }
        strip.fit(in: available)
    }

    func show(formatting enabled: Bool, mode: Bool) {
        if formatting.isHidden == enabled { formatting.isHidden = !enabled }
        if modeItem.isHidden == mode { modeItem.isHidden = !mode }
    }
}
