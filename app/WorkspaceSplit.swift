import AppKit

// Keep AppKit's split-view drag target without painting a full-height rule
// beside the floating glass.
private final class WorkspaceDivider: NSSplitView {
    override var dividerColor: NSColor { .clear }
}

final class WorkspaceSplit: NSSplitViewController {
    let files: NSSplitViewItem
    let document: NSSplitViewItem
    let find = NSSplitViewItemAccessoryViewController()
    static let gutter: CGFloat = 8
    let sidebarGlass = Glass(radius: 22)
    private let preferredWidth: NSLayoutConstraint

    init(_ workspace: WorkspaceView) {
        let sidebar = workspace.sidebar
        let column = NSViewController()
        let backing = Panel(fill: .page)
        backing.frame = NSRect(x: 0, y: 0, width: 248, height: workspace.frame.height)
        column.view = backing
        // A plain split item avoids stacking the default sidebar material
        // behind the native Liquid Glass surface.
        sidebarGlass.translatesAutoresizingMaskIntoConstraints = false
        backing.addSubview(sidebarGlass)
        let safe = backing.safeAreaLayoutGuide
        let inset = Self.gutter
        NSLayoutConstraint.activate([
            sidebarGlass.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: inset),
            sidebarGlass.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -inset),
            sidebarGlass.topAnchor.constraint(equalTo: safe.topAnchor, constant: inset),
            sidebarGlass.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -inset),
        ])
        sidebarGlass.content.clipsToBounds = true
        sidebar.pin(to: sidebarGlass.content)
        sidebar.setAccessibilityRole(.group)
        sidebar.setAccessibilityLabel("Sidebar")
        preferredWidth = column.view.widthAnchor.constraint(equalToConstant: 248)
        preferredWidth.priority = .init(251)
        preferredWidth.isActive = true
        files = NSSplitViewItem(viewController: column)
        files.canCollapse = true
        files.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        files.minimumThickness = 205
        files.maximumThickness = 440
        files.holdingPriority = .init(260)

        let content = NSViewController()
        content.view = workspace
        document = NSSplitViewItem(viewController: content)
        document.automaticallyAdjustsSafeAreaInsets = true
        document.minimumThickness = 470
        find.view = workspace.find
        if #available(macOS 26.1, *) { find.preferredScrollEdgeEffectStyle = .soft }
        find.isHidden = true
        workspace.find.isHidden = true
        document.topAlignedAccessoryViewControllers = [find]

        super.init(nibName: nil, bundle: nil)
        splitView = WorkspaceDivider(frame: workspace.frame)
        splitView.dividerStyle = .thin
        splitView.isVertical = true
        splitViewItems = [files, document]
        workspace.header.trackedSplit = splitView
    }
    required init?(coder: NSCoder) { fatalError() }

    var sidebarWidth: CGFloat {
        get {
            let width = files.viewController.view.frame.width
            return width > 0 && !files.isCollapsed ? width : preferredWidth.constant
        }
        set {
            preferredWidth.constant = min(files.maximumThickness, max(files.minimumThickness, newValue))
            if !files.isCollapsed { splitView.setPosition(preferredWidth.constant, ofDividerAt: 0) }
        }
    }
    var sidebarVisible: Bool {
        get { !files.isCollapsed }
        set {
            guard newValue == files.isCollapsed else { return }
            if !newValue { preferredWidth.constant = sidebarWidth }
            files.isCollapsed = !newValue
            splitView.layoutSubtreeIfNeeded()
        }
    }
}
