import AppKit
import ZirconiaShared
import ZirconiaStorage

private final class FolderMatchRow: NSTableCellView {
    let toggle = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let file = label("", 13, .medium, .ink)
    let folder = label("", 11.5, .regular, .mutedInk)
    let count = label("", 12, .medium, .secondaryLabelColor)
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        count.alignment = .right
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        folder.lineBreakMode = .byTruncatingMiddle
        add(toggle, file, folder, count)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        toggle.place(8, bounds.midY - 11, 21, 22)
        file.place(36, 5, bounds.width - 105, 18)
        folder.place(36, 24, bounds.width - 105, 16)
        count.placeCount(bounds.width - 69, centerY: bounds.midY, width: 56)
    }
}

extension Workspace {
    @discardableResult func findInFolder(_ folder: String? = nil) -> FolderReplace? {
        guard let session, window.attachedSheet == nil, flush() else { return nil }
        let area = NSRect(
            x: 0, y: 0, width: min(840, window.frame.width - 42), height: min(575, window.frame.height - 95))
        let panel = NSPanel(contentRect: area, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.titlebarAppearsTransparent = true
        panel.title = "Find and Replace in \(session.vault.root.lastPathComponent)"
        panel.contentMinSize = NSSize(width: 660, height: 420)
        let search = FolderReplace(frame: area)
        search.workspace = self
        search.session = session
        if let folder { search.include.stringValue = FolderQuery.mask(for: folder) }
        if file != nil {
            let selection = editor.sourceSelection
            if selection.length > 0 && selection.length < 160 {
                search.find.stringValue = editor.source.slice(selection)
            }
        }
        panel.contentView = search
        panel.initialFirstResponder = search.find
        window.beginSheet(panel)
        panel.makeFirstResponder(search.find)
        search.find.selectText(nil)
        return search
    }
}

/// Preview and apply are separate actions. A change to any input discards
/// the entire pending preview. An edit is never written from a stale query.
final class FolderReplace: Panel, NSTextFieldDelegate, NSTableViewDelegate, NSTableViewDataSource {
    let glass = Glass(radius: 20, interactive: true)
    weak var workspace: Workspace?
    weak var session: VaultSession?
    let options = FindOptions()
    let find = NSTextField()
    let replacement = NSTextField()
    let include = NSTextField()
    let exclude = NSTextField()
    private let includeLabel = label("Include", 12, .medium, .mutedInk)
    private let excludeLabel = label("Exclude", 12, .medium, .mutedInk)
    let preview = ActionButton(title: "Preview", tip: "Preview matches (Return)", size: 13, weight: .medium)
    let apply = ActionButton(title: "Replace", tip: "Replace matches in selected files", size: 13, weight: .medium)
    let close = ActionButton(title: "Close", tip: "Close (Esc)", size: 13, weight: .medium)
    private let issues = ActionButton("exclamationmark.triangle", title: "Details", tip: "Show skipped files", size: 12)
    private let status = label("", 12, .regular, .mutedInk)
    private let hint = label("", 13, .regular, .mutedInk)
    let previousPage = ActionButton("chevron.left", tip: "Previous page of files", size: 12)
    let nextPage = ActionButton("chevron.right", tip: "Next page of files", size: 12)
    private let pageNumber = label("", 12, .medium, .mutedInk)
    private var pageStarts = [""]
    private var following: String?
    private let all = NSButton(checkboxWithTitle: "Select All", target: nil, action: nil)
    private let scroll = NSScrollView()
    private let list = Panel()
    let table = NSTableView()
    let detail = ChangePreview()
    private let indicator = NSProgressIndicator()
    private let worker = DispatchQueue(label: "Zirconia.folder-edits", qos: .userInitiated)
    private var progress: Progress?
    private var timer: Timer?
    private var failures = [String]()
    private var staged: FolderQuery?
    private var changed = [FolderChange]()
    private(set) var files = [FolderChange]()
    private(set) var selected = IndexSet()
    private(set) var writing = false
    private var inputs: [NSTextField] { [find, replacement, include, exclude] }
    private var action: FolderQuery {
        FolderQuery(
            search: options.query(find.liveValue), replacement: replacement.liveValue,
            include: include.liveValue, exclude: exclude.liveValue)
    }
    private var eligible: IndexSet { IndexSet(files.indices.filter { files[$0].eligible }) }
    private var undoing: Bool { !changed.isEmpty }

    override init(frame: NSRect) {
        super.init(frame: frame)
        glass.pin(to: self)
        for control in inputs {
            configurePatternField(control)
            control.bezelStyle = .roundedBezel
            control.delegate = self
        }
        find.placeholderString = "Find in folder"
        find.setAccessibilityLabel("Find in folder")
        replacement.placeholderString = "Replace with"
        replacement.setAccessibilityLabel("Replacement text")
        include.placeholderString = "All files, e.g. *.md, *.txt"
        exclude.placeholderString = "e.g. Archive/, **/draft*"
        include.setAccessibilityLabel("Include file globs")
        exclude.setAccessibilityLabel("Exclude file globs")
        for field in [include, exclude] {
            field.toolTip =
                "Separate file patterns with commas. Use * for names, **/ for nested folders and ? for one character."
        }
        for button in [preview, apply, close] { button.useBezel() }
        close.keyEquivalent = "\u{1b}"
        preview.keyEquivalent = "\r"
        preview.run = { [weak self] in self?.prepare() }
        apply.run = { [weak self] in self?.commit() }
        close.run = { [weak self] in self?.end() }
        issues.run = { [weak self] in self?.showIssues() }
        options.onChange = { [weak self] in
            guard let self else { return }
            self.find.placeholderString = self.options.mode == .text ? "Find in folder" : self.options.mode.hint
            self.replacement.placeholderString = self.options.mode == .text ? "Replace with" : "Replace with, e.g. $1"
            self.invalidate()
        }
        detail.onOpen = { [weak self] path, range in
            guard let self, !self.writing, let owner = self.workspace else { return }
            self.end()
            if owner.current == path, owner.file != nil {
                owner.editor.focus(range)
            } else {
                owner.open(path, asSource: true, selection: range)
            }
        }
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isDisplayedWhenStopped = false
        hint.alignment = .center
        hint.usesSingleLineMode = false
        hint.maximumNumberOfLines = 4
        hint.lineBreakMode = .byWordWrapping
        all.allowsMixedState = true
        all.target = self
        all.action = #selector(toggleAll)
        all.font = .systemFont(ofSize: 12, weight: .medium)
        previousPage.run = { [weak self] in self?.changePage(back: true) }
        nextPage.run = { [weak self] in self?.changePage(back: false) }
        pageNumber.alignment = .center
        setupTable()
        glass.content.add(
            previousPage, pageNumber, nextPage,
            find, options, preview, replacement, includeLabel, include, excludeLabel, exclude, all, list, detail, hint,
            indicator, status, issues, close, apply)
        invalidate()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func setupTable() {
        let column = NSTableColumn(identifier: .init("match"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 46
        table.intercellSpacing = .zero
        table.style = .inset
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(openRow)
        table.setAccessibilityLabel("Matching files")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = table
        list.addSubview(scroll)
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let col = floor((w - 52) / 2)
        let fileWidth = floor((w - 52) * 0.36)
        find.place(18, 12, w - 323, 28)
        options.place(w - 300, 12, 168, 27)
        preview.place(w - 122, 10, 104, 31)
        replacement.place(18, 47, w - 36, 27)
        includeLabel.place(20, 87, 55, 18)
        include.place(76, 82, col - 58, 26)
        excludeLabel.place(col + 36, 87, 53, 18)
        exclude.place(col + 92, 82, col - 58, 26)
        all.place(26, 124, fileWidth - (previousPage.isHidden ? 15 : 112), 22)
        previousPage.place(fileWidth - 89, 122, 24, 26)
        pageNumber.placeCount(fileWidth - 65, centerY: 135, width: 55)
        nextPage.place(fileWidth - 10, 122, 24, 26)
        list.place(18, 154, fileWidth, h - 213)
        scroll.place(3, 5, fileWidth - 6, list.bounds.height - 10)
        table.sizeLastColumnToFit()
        detail.place(fileWidth + 34, 122, w - fileWidth - 52, h - 181)
        hint.place(44, (h - 3) / 2, w - 88, 84)
        indicator.place(18, h - 38, 17, 17)
        let left: CGFloat = progress == nil ? 20 : 43
        status.placeCount(left, centerY: h - 29.5, width: w - left - (issues.isHidden ? 280 : 367))
        issues.place(w - 364, h - 44, 83, 29)
        close.place(w - 273, h - 46, 91, 33)
        apply.place(w - 173, h - 46, 155, 33)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { files.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard files.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("folder-match")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? FolderMatchRow) ?? FolderMatchRow()
        cell.identifier = id
        let item = files[row]
        cell.file.stringValue = item.path.ns.lastPathComponent
        cell.folder.stringValue =
            item.path.parentPath.isEmpty ? (session?.vault.root.lastPathComponent ?? "") : item.path.parentPath
        cell.count.stringValue = item.count.formatted()
        cell.toolTip = item.eligible ? item.path : "\(item.path) has no changes"
        cell.toggle.tag = row
        cell.toggle.target = self
        cell.toggle.action = #selector(toggleRow(_:))
        cell.toggle.setAccessibilityLabel("Change \(item.path)")
        cell.toggle.isEnabled = item.eligible && !writing
        cell.toggle.state = selected.contains(row) ? .on : .off
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        detail.select(files.indices.contains(row) ? files[row] : nil, query: staged)
    }
    @objc private func toggleRow(_ sender: NSButton) {
        let row = sender.tag
        guard !writing, files.indices.contains(row), files[row].eligible else { return }
        if sender.state == .on { selected.insert(row) } else { selected.remove(row) }
        table.selectRowIndexes([row], byExtendingSelection: false)
        updateSelection()
    }
    @objc private func toggleAll() {
        guard !writing else { return }
        selected = selected == eligible ? [] : eligible
        table.reloadData(forRowIndexes: IndexSet(files.indices), columnIndexes: [0])
        updateSelection()
    }
    @objc private func openRow() { detail.openCurrent() }
    private func updateSelection() {
        let options = eligible
        all.state = selected.isEmpty ? .off : (selected == options ? .on : .mixed)
        all.isEnabled = !options.isEmpty && !writing
        apply.isEnabled = !selected.isEmpty && !writing
        let verb = staged?.replacement.isEmpty == true ? "Delete from" : "Replace in"
        apply.title = "\(verb) \(selected.count) File\(selected.count==1 ? "" : "s")"
        let matches = files.reduce(0) { $0 + $1.count }
        let total = files.count
        let chosen = selected.reduce(0) { $0 + files[$1].count }
        message(
            "\(matches.formatted()) \(matches==1 ? "match":"matches") in \(total) \(total==1 ? "file":"files")  ·  \(chosen.formatted()) selected"
        )
    }
    func controlTextDidBeginEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField { preparePatternInput(field) }
    }
    func controlTextDidChange(_ obj: Notification) { invalidate() }
    private func message(_ value: String) {
        status.stringValue = value
        status.toolTip = value
    }
    private func setRows(_ values: [FolderChange]) {
        detail.select(nil, query: nil)
        files = values
        selected = eligible
        list.isHidden = values.isEmpty
        all.isHidden = values.isEmpty
        hint.isHidden = !values.isEmpty
        table.reloadData()
        if !values.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
            table.scrollRowToVisible(0)
            detail.select(values[0], query: staged)
            updateSelection()
        }
    }
    private func present(_ warnings: [String]) {
        failures = warnings
        issues.isHidden = warnings.isEmpty
        issues.toolTip = warnings.first
        needsLayout = true
    }
    private func updatePages() {
        let paged = pageStarts.count > 1 || following != nil
        previousPage.isHidden = !paged
        nextPage.isHidden = !paged
        pageNumber.isHidden = !paged
        pageNumber.stringValue = "Page \(pageStarts.count)"
        previousPage.isEnabled = pageStarts.count > 1 && progress == nil
        nextPage.isEnabled = following != nil && progress == nil
        all.title = paged ? "This Page" : "Select All"
        all.setAccessibilityLabel(paged ? "Select all changes on this page" : "Select all changes")
        needsLayout = true
    }
    private func changePage(back: Bool) {
        guard !writing, progress == nil else { return }
        var starts = pageStarts
        if back && starts.count > 1 {
            starts.removeLast()
        } else if !back, let following {
            starts.append(following)
        } else {
            return
        }
        changed = []
        lockInputs(false)
        prepare(pages: starts)
    }
    private func invalidate() {
        guard !writing, !undoing else { return }
        stopProgress()
        staged = nil
        following = nil
        pageStarts = [""]
        updatePages()
        setRows([])
        present([])
        hint.textColor = .mutedInk
        hint.stringValue = "Preview matches to choose which files to change."
        message("Local text files up to 16 MB")
        apply.isEnabled = false
        apply.title = "Replace"
    }
    private func startProgress(_ text: String) -> Progress {
        let progress = Progress(totalUnitCount: 0)
        self.progress = progress
        indicator.startAnimation(nil)
        message(text + "…")
        preview.isEnabled = false
        apply.isEnabled = false
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            let total = progress.totalUnitCount
            if total > 0 { self?.message("\(text) \(progress.completedUnitCount) of \(total)…") }
        }
        needsLayout = true
        return progress
    }
    private func stopProgress() {
        timer?.invalidate()
        timer = nil
        progress?.cancel()
        progress = nil
        indicator.stopAnimation(nil)
        preview.isEnabled = !undoing && !writing
        needsLayout = true
    }
    private func prepare(pages: [String] = [""]) {
        guard let vault = session?.vault, !writing, !undoing else { return }
        invalidate()
        let request = action
        guard !request.search.pattern.isEmpty else {
            window?.makeFirstResponder(find)
            hint.stringValue = "Enter a search pattern."
            return
        }
        hint.stringValue = "Checking the folder for matching files…"
        let progress = startProgress("Searching")
        worker.async { [weak self] in
            guard !progress.isCancelled else { return }
            let result = Result { try request.preview(in: vault, after: pages.last ?? "", progress: progress) }
            DispatchQueue.main.async {
                guard let self, self.progress === progress else { return }
                self.stopProgress()
                guard self.action == request else {
                    self.invalidate()
                    return
                }
                do {
                    let plan = try result.get()
                    self.staged = request
                    self.pageStarts = pages
                    self.following = plan.next
                    self.updatePages()
                    self.present(plan.issues)
                    self.setRows(plan.files)
                    if plan.files.isEmpty {
                        self.hint.stringValue =
                            self.previousPage.isHidden
                            ? "No matches in the selected files." : "No matches on this page."
                        self.message(plan.issues.isEmpty ? "No changes" : "Some files were skipped")
                    }
                } catch {
                    self.hint.textColor = .systemRed
                    self.hint.stringValue = error.localizedDescription
                    self.message("Review the search options")
                }
            }
        }
    }
    private func lockInputs(_ locked: Bool) {
        for control in inputs { control.isEnabled = !locked }
        for case let control as NSControl in options.subviews { control.isEnabled = !locked }
        preview.isEnabled = !locked
    }
    private func commit() {
        guard let owner = workspace, let session, owner.session === session, !writing, progress == nil else { return }
        let undo = undoing
        guard undo || (action == staged && !selected.isEmpty) else {
            invalidate()
            return
        }
        let changes = undo ? changed : selected.map { files[$0] }
        let busy = Set(session.workspaces.filter(\.edited).map(\.current))
        writing = true
        owner.pendingFileOperations += 1
        close.isEnabled = false
        lockInputs(true)
        setRows([])
        present([])
        let text = undo ? "Undoing changes" : "Applying changes"
        hint.stringValue = text + "…"
        let progress = startProgress(text)
        updatePages()
        worker.async {
            let result = FolderPreview.write(changes, in: session.vault, undo: undo, busy: busy, progress: progress)
            DispatchQueue.main.async {
                defer { owner.finishFileOperation() }
                self.writing = false
                self.stopProgress()
                self.close.isEnabled = true
                self.changed = undo ? [] : result.files
                self.lockInputs(self.undoing)
                self.staged = nil
                self.apply.isEnabled = self.undoing
                self.apply.title = self.undoing ? "Undo Changes" : "Replace"
                self.apply.setAccessibilityLabel(self.undoing ? "Undo Changes" : "Replace matches in selected files")
                self.updatePages()
                self.present(result.issues)
                let count = result.files.count
                let verb = undo ? "Restored" : "Changed"
                let availability =
                    self.previousPage.isHidden ? "close this window" : "change pages or close this window"
                self.hint.stringValue =
                    "\(verb) \(count) file\(count==1 ? "" : "s")."
                    + (self.undoing ? "\nYou can undo these changes until you \(availability)." : "")
                let skipped = result.issues.count
                self.message(
                    skipped == 0 ? "Finished" : "Skipped \(skipped) file\(skipped == 1 ? "" : "s"). See Details.")
                if count > 0 { session.events(result.files.map(\.path)) }
            }
        }
    }
    private func showIssues() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 433, height: 208))
        let text = NSTextView(frame: scroll.bounds)
        text.string = failures.joined(separator: "\n\n")
        text.isEditable = false
        text.font = .systemFont(ofSize: 12)
        text.textContainerInset = NSSize(width: 10, height: 12)
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        let popover = NSPopover()
        let controller = NSViewController()
        controller.view = scroll
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.show(relativeTo: issues.bounds, of: issues, preferredEdge: .maxY)
    }
    private func end() {
        guard !writing, let window else { return }
        stopProgress()
        detail.select(nil, query: nil)
        window.sheetParent?.endSheet(window)
    }
}
