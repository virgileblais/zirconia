import AppKit
import ZirconiaCore
import ZirconiaShared

final class ModePicker: NSSegmentedControl {
    var onChange: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        segmentCount = 2
        trackingMode = .selectOne
        segmentDistribution = .fillEqually
        segmentStyle = .automatic
        controlSize = .large
        setLabel("Live", forSegment: 0)
        setLabel("Raw", forSegment: 1)
        selectedSegment = 0
        setAccessibilityLabel("Editor mode")
        toolTip = "Toggle Live/Raw (⇧⌘E)"
        target = self
        action = #selector(selectMode)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func selectMode() { onChange?(selectedSegment == 0) }
}

final class WorkspaceView: Panel {
    weak var split: WorkspaceSplit?
    private var restoreSidebar = true
    private(set) var welcome: WelcomeView?
    func showWelcome(folder: @escaping () -> Void, file: @escaping () -> Void) {
        dismissWelcome()
        header.bar.isVisible = false
        restoreSidebar = sidebarVisible
        sidebarVisible = false
        let landing = WelcomeView(openFolder: folder, openFile: file)
        welcome = landing
        landing.pin(to: self)
        window?.makeFirstResponder(landing.open)
    }
    func dismissWelcome() {
        guard let welcome else { return }
        welcome.removeFromSuperview()
        self.welcome = nil
        header.bar.isVisible = true
        sidebarVisible = restoreSidebar
    }
    let editor = SourceEditor()
    let sidebar = Navigator()
    let header = WorkspaceToolbar()
    var toolbar: FormattingBar { header.strip }
    var mode: ModePicker { header.mode }
    var back: ToolbarCommand { header.back }
    var forward: ToolbarCommand { header.forward }
    let find = FindBar()
    let page = Panel(fill: .page)
    private let readShield = Panel()
    private let toast = label("", 12.5, .medium, .ink)
    private let toastGlass = Glass(radius: 15)
    private var hideNotice: DispatchWorkItem?
    private var viewer: NSView?
    private var hasNote = false
    private var sourcePreview = false
    private var editable = false
    var sidebarWidth: CGFloat {
        get { split?.sidebarWidth ?? 248 }
        set { split?.sidebarWidth = newValue }
    }
    var sidebarVisible: Bool {
        get { split?.sidebarVisible ?? false }
        set { split?.sidebarVisible = newValue }
    }
    var formatVisible = true { didSet { updateHeader() } }
    private var showFind = false {
        didSet {
            guard oldValue != showFind else { return }
            find.isHidden = !showFind
            split?.find.isHidden = !showFind
        }
    }
    override var mouseDownCanMoveWindow: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = .page
        page.clipsToBounds = true
        page.translatesAutoresizingMaskIntoConstraints = false
        editor.pin(to: page)
        toolbar.editor = editor
        find.editor = editor
        find.onClose = { [weak self] in self?.closeFind() }
        toast.alignment = .center
        toast.translatesAutoresizingMaskIntoConstraints = false
        let content = toastGlass.content
        content.addSubview(toast)
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            toast.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            toast.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32),
        ])
        toastGlass.isHidden = true
        add(page, toastGlass)
        // Resize the actual viewport whenever AppKit adds or removes a
        // native tab row. This also bounds the editor's I-beam cursor rects.
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            page.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        header.fit(width: w, sidebarVisible: sidebarVisible)
        let tw = min(w - 30, ceil(toast.intrinsicContentSize.width) + 38)
        toastGlass.place((w - tw) / 2, h - safeAreaInsets.bottom - 56, tw, 36)
    }

    // Hold the last frame, including its toolbar and selection, until the
    // destination has been read and parsed. No temporary blank document.
    func prepareForRead() {
        find.cancelPending()
        if readShield.superview == nil { readShield.pin(to: page) }
        editor.text.isEditable = false
    }

    private func updateHeader() {
        header.show(formatting: hasNote && formatVisible, mode: hasNote || sourcePreview)
    }

    func show(path: String, view: NSView? = nil, fileKind: FileKind) {
        find.cancelPending()
        readShield.removeFromSuperview()
        editor.text.isEditable = true
        viewer?.removeFromSuperview()
        viewer = view
        editable = view == nil
        editor.isHidden = !editable
        hasNote = editable && fileKind == .markdown
        sourcePreview = path.supportsSourcePreview
        header.showParents(of: path)
        updateHeader()
        if sourcePreview { mode.selectedSegment = editable ? 1 : 0 }
        if let view { view.pin(to: page) }
        showFind = false
        needsLayout = true
    }

    func notice(_ message: String) {
        hideNotice?.cancel()
        toast.stringValue = message
        toast.toolTip = message
        toastGlass.isHidden = false
        needsLayout = true
        let work = DispatchWorkItem { [weak self] in self?.toastGlass.isHidden = true }
        hideNotice = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }
    func openFind(replace: Bool = false) {
        guard editable else { return }
        showFind = true
        window?.contentView?.layoutSubtreeIfNeeded()
        find.start(replace: replace)
        window?.contentView?.layoutSubtreeIfNeeded()
    }
    func closeFind() {
        find.cancelPending()
        showFind = false
        window?.makeFirstResponder(editor.text)
    }
}
