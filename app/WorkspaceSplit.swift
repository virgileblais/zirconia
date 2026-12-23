import AppKit

/// AppKit supplies the sidebar, its material and the resize boundary.
/// The editor remains inside the safe area of the adjacent pane. Only AppKit's
/// extension of the document edges may pass underneath the file tree.
final class WorkspaceSplit: NSSplitViewController {
    let files: NSSplitViewItem
    let document: NSSplitViewItem
    let find = NSSplitViewItemAccessoryViewController()
    let status = NSSplitViewItemAccessoryViewController()
    let background: NSBackgroundExtensionView
    private let preferredWidth: NSLayoutConstraint

    init(_ workspace: WorkspaceView) {
        let sidebar = workspace.sidebar
        let column = NSViewController()
        column.view = NSView(frame: NSRect(x: 0, y: 0, width: 248, height: workspace.frame.height))
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        column.view.addSubview(sidebar)
        let safe = column.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            sidebar.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: safe.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        ])
        preferredWidth = column.view.widthAnchor.constraint(equalToConstant: 248)
        preferredWidth.priority = .init(251)
        preferredWidth.isActive = true
        files = NSSplitViewItem(sidebarWithViewController: column)
        files.canCollapse = true
        files.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        files.minimumThickness = 205
        files.maximumThickness = 440
        files.holdingPriority = .init(260)

        let content = NSViewController()
        background = NSBackgroundExtensionView(frame: workspace.frame)
        background.automaticallyPlacesContentView = false
        background.contentView = workspace
        // Extend only at the sidebar. TextKit's scroll view must meet the
        // window edge to let the toolbar's scroll edge effect work.
        workspace.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            workspace.leadingAnchor.constraint(equalTo: background.safeAreaLayoutGuide.leadingAnchor),
            workspace.trailingAnchor.constraint(equalTo: background.safeAreaLayoutGuide.trailingAnchor),
            workspace.topAnchor.constraint(equalTo: background.topAnchor),
            workspace.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        content.view = background
        document = NSSplitViewItem(viewController: content)
        document.automaticallyAdjustsSafeAreaInsets = true
        document.minimumThickness = 470
        find.view = workspace.find
        find.isHidden = true
        workspace.find.isHidden = true
        document.topAlignedAccessoryViewControllers = [find]
        status.view = workspace.status
        status.isHidden = true
        document.bottomAlignedAccessoryViewControllers = [status]

        super.init(nibName: nil, bundle: nil)
        splitView.isVertical = true
        splitView.frame = workspace.frame
        splitViewItems = [files, document]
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
