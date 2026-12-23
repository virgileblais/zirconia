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
final class WorkspaceToolbar: NSObject, NSToolbarDelegate {
    let bar = NSToolbar(identifier: "Zirconia.Document")
    let back = ToolbarCommand("Back", symbol: "chevron.left", label: "Go back", navigation: true)
    let forward = ToolbarCommand("Forward", symbol: "chevron.right", label: "Go forward", navigation: true)
    let sidebar = ToolbarCommand("Sidebar", symbol: "sidebar.left", label: "Toggle Sidebar", navigation: true)
    let brand = NSToolbarItem(itemIdentifier: .init("Zirconia.Logo"))
    let formatting = NSToolbarItem(itemIdentifier: .init("Zirconia.Formatting"))
    let modeItem = NSToolbarItem(itemIdentifier: .init("Zirconia.Mode"))
    let mode = ModePicker()
    let strip = FormattingBar()

    override init() {
        super.init()
        bar.displayMode = .iconOnly
        bar.allowsDisplayModeCustomization = false
        bar.delegate = self
        back.isEnabled = false
        forward.isEnabled = false
        let logo = NSImageView()
        logo.image = .zirconiaLogo
        logo.imageScaling = .scaleProportionallyDown
        logo.setAccessibilityLabel("Zirconia")
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 32), logo.heightAnchor.constraint(equalToConstant: 32),
        ])
        brand.label = "Zirconia"
        brand.isBordered = false
        brand.autovalidates = false
        brand.isNavigational = true
        brand.visibilityPriority = .high
        brand.view = logo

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
            brand.itemIdentifier, sidebar.itemIdentifier, .sidebarTrackingSeparator,
            back.itemIdentifier, forward.itemIdentifier,
            .flexibleSpace, formatting.itemIdentifier, .flexibleSpace, modeItem.itemIdentifier,
        ]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        [brand, sidebar, back, forward, formatting, modeItem].first { $0.itemIdentifier == id }
    }

    func fit(width: CGFloat, sidebarVisible: Bool) {
        // The traffic lights, logo and momentary sidebar button move into
        // the document's row when the split view collapses.
        strip.fit(in: width - (sidebarVisible ? 232 : 422))
    }

    func show(formatting enabled: Bool, mode: Bool) {
        if formatting.isHidden == enabled { formatting.isHidden = !enabled }
        if modeItem.isHidden == mode { modeItem.isHidden = !mode }
    }
}
