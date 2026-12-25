import AppKit
import ZirconiaShared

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
    weak var trackedSplit: NSSplitView?
    private let boundary = NSToolbarItem.Identifier("Zirconia.ColumnBoundary")
    let back = ToolbarCommand("Back", symbol: "chevron.left", label: "Go back", navigation: true)
    let forward = ToolbarCommand("Forward", symbol: "chevron.right", label: "Go forward", navigation: true)
    let sidebar = ToolbarCommand("Sidebar", symbol: "sidebar.left", label: "Toggle Sidebar", navigation: true)
    let brand = NSToolbarItem(itemIdentifier: .init("Zirconia.Logo"))
    let location = NSToolbarItem(itemIdentifier: .init("Zirconia.Location"))
    let breadcrumbs = NSPathControl()
    private lazy var pathWidth = breadcrumbs.widthAnchor.constraint(equalToConstant: 60)
    private var naturalWidth: CGFloat = 0
    var onFolder: ((String) -> Void)?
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

        breadcrumbs.translatesAutoresizingMaskIntoConstraints = false
        breadcrumbs.pathStyle = .standard
        breadcrumbs.isEditable = false
        breadcrumbs.setDraggingSourceOperationMask([], forLocal: true)
        breadcrumbs.setDraggingSourceOperationMask([], forLocal: false)
        breadcrumbs.backgroundColor = .clear
        breadcrumbs.target = self
        breadcrumbs.action = #selector(selectFolder)
        breadcrumbs.setAccessibilityLabel("Containing folders")
        pathWidth.isActive = true
        location.label = "Containing folders"
        location.view = breadcrumbs
        location.isBordered = false
        location.autovalidates = false
        location.isHidden = true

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
            brand.itemIdentifier, sidebar.itemIdentifier, boundary,
            back.itemIdentifier, forward.itemIdentifier, location.itemIdentifier,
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
        if id == boundary, let trackedSplit {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: trackedSplit, dividerIndex: 0)
        }
        return [brand, sidebar, back, forward, location, formatting, modeItem].first { $0.itemIdentifier == id }
    }

    func stopTracking() {
        // The tracking item retains the split view, which contains this header's owner.
        if let index = bar.items.firstIndex(where: { $0.itemIdentifier == boundary }) {
            bar.removeItem(at: index)
        }
        trackedSplit = nil
    }

    func showParents(of file: String) {
        let parent = file.parentPath
        let names = parent.split(separator: "/").map(String.init)
        guard names != breadcrumbs.pathItems.map(\.title) else { return }
        // Supplying the relative components directly avoids asking AppKit
        // to resolve file icons or expose the absolute storage path.
        let items = names.map { name in
            let item = NSPathControlItem()
            item.attributedTitle = NSAttributedString(
                string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)])
            return item
        }
        naturalWidth = ceil(items.reduce(0) { $0 + $1.attributedTitle.size().width + 20 })
        breadcrumbs.pathItems = items
        breadcrumbs.toolTip = parent.isEmpty ? nil : parent
        location.isHidden = items.isEmpty
    }

    @objc private func selectFolder() {
        guard let clicked = breadcrumbs.clickedPathItem,
            let i = breadcrumbs.pathItems.firstIndex(of: clicked)
        else { return }
        onFolder?(breadcrumbs.pathItems[...i].map(\.title).joined(separator: "/"))
    }

    func fit(width: CGFloat, sidebarVisible: Bool) {
        // The traffic lights, logo and momentary sidebar button move into
        // the document's row when the split view collapses.
        let remaining = width - (sidebarVisible ? 232 : 422)
        let limit = formatting.isHidden ? remaining : min(remaining - 176, remaining * 0.32)
        let path = min(naturalWidth, max(48, limit))
        if path > 0 && pathWidth.constant != floor(path) { pathWidth.constant = floor(path) }
        strip.fit(in: remaining - path)
    }

    func show(formatting enabled: Bool, mode: Bool) {
        if !enabled { strip.palette?.close() }
        if formatting.isHidden == enabled { formatting.isHidden = !enabled }
        if modeItem.isHidden == mode { modeItem.isHidden = !mode }
    }
}
