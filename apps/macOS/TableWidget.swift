import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

private final class GridHeader: NSTableHeaderCell {
    var dataIndex = -1
    var letter = ""
    var selected = false
    override func draw(withFrame frame: NSRect, in controlView: NSView) {
        (selected ? NSColor.zircon.withAlphaComponent(0.12) : NSColor.subtle).setFill()
        frame.fill()
        NSColor.hairline.setFill()
        NSRect(x: frame.maxX - 1, y: frame.minY, width: 1, height: frame.height).fill()
        NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1).fill()
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let rect = NSRect(
            x: frame.minX + 11, y: frame.midY - 8, width: max(0, frame.width - TableSizing.headerPadding(letter)),
            height: 17)
        stringValue.draw(
            in: rect,
            withAttributes: [
                .font: TableSizing.headerFont,
                .foregroundColor: NSColor.ink, .paragraphStyle: p,
            ])
        let letters: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: selected ? NSColor.zircon : NSColor.secondaryLabelColor,
        ]
        letter.draw(
            at: NSPoint(
                x: frame.maxX - letter.size(withAttributes: letters).width - 9,
                y: frame.midY - 6), withAttributes: letters)
    }
}

private final class GridHeaderView: NSTableHeaderView {
    var menuForColumn: ((Int) -> NSMenu?)?
    var selectColumn: ((Int, Bool) -> Void)?
    private var widget: TableWidget? { (tableView as? GridTable)?.widget }

    override func resetCursorRects() {
        super.resetCursorRects()
        widget?.addResizeCursors(to: self)
    }
    override func mouseDragged(with event: NSEvent) {
        if widget?.trackResize(event) != true { super.mouseDragged(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if widget?.trackResize(event) != true { super.mouseUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let i = column(at: convert(event.locationInWindow, from: nil))
        return i > 0 ? menuForColumn?(i - 1) : nil
    }
    override func mouseDown(with event: NSEvent) {
        if widget?.beginResize(event, in: self) == true { return }
        let point = convert(event.locationInWindow, from: nil)
        let i = column(at: point)
        if i > 0 && headerRect(ofColumn: i).insetBy(dx: 4, dy: 0).contains(point) {
            // Finish a pending cell edit in its original column before
            // AppKit begins tracking the drag and reorders its views.
            let edit = event.clickCount == 2
            selectColumn?(i - 1, edit)
            if edit { return }
        }
        super.mouseDown(with: event)
    }
}

private final class GridTable: NSTableView {
    weak var widget: TableWidget?
    var select: ((Int, Int, Bool) -> Void)?
    var menuFor: ((Int, Int) -> NSMenu?)?
    var onBlur: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() {
        super.resetCursorRects()
        widget?.addResizeCursors(to: self)
    }
    // Row views and their labels are presentation-only. Even a hit directly
    // on the rendered value must go through the same selection/edit path.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onBlur?()
        return true
    }
    override func mouseDown(with event: NSEvent) {
        if widget?.beginResize(event, in: self) == true { return }
        let p = convert(event.locationInWindow, from: nil)
        let row = row(at: p)
        let col = column(at: p)
        if col >= 0 && (row >= 0 || numberOfRows == 0) {
            let editing = event.clickCount == 2
            if col > 0 && row >= 0 && !editing {
                widget?.beginDrag(row, col - 1, extend: event.modifierFlags.contains(.shift))
            } else {
                select?(max(0, row), col - 1, editing)
                if col == 0 && row >= 0 && !editing { super.mouseDown(with: event) }
            }
        } else {
            super.mouseDown(with: event)
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if widget?.trackResize(event) == true { return }
        guard let widget, widget.trackingCells else { return super.mouseDragged(with: event) }
        autoscroll(with: event)
        let p = convert(event.locationInWindow, from: nil)
        widget.drag(to: row(at: p), column(at: p) - 1)
    }
    override func mouseUp(with event: NSEvent) {
        if widget?.trackResize(event) == true { return }
        guard let widget, widget.trackingCells else { return super.mouseUp(with: event) }
        let p = convert(event.locationInWindow, from: nil)
        widget.endDrag(at: row(at: p), column(at: p) - 1)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let i = column(at: p)
        return i < 0 ? nil : menuFor?(max(0, row(at: p)), i - 1)
    }
    var key: ((UInt16, Bool) -> Bool)?
    var startTyping: ((NSEvent) -> Void)?
    @objc func copy(_ sender: Any?) { widget?.writeSelection(to: .general, cut: false) }
    @objc func cut(_ sender: Any?) { widget?.writeSelection(to: .general, cut: true) }
    @objc func paste(_ sender: Any?) { widget?.paste(from: .general) }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
            key?(event.keyCode, event.modifierFlags.contains(.shift)) == true
        {
            return
        }
        if event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
            let chars = event.characters, !chars.isEmpty, chars.rangeOfCharacter(from: .controlCharacters) == nil
        {
            startTyping?(event)
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class GridCell: Panel {
    let value = label("", 13)
    var header: GridHeader? {
        didSet {
            value.isHidden = header != nil
            needsDisplay = true
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        if let header { header.draw(withFrame: bounds, in: self) } else { super.draw(dirtyRect) }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        value.usesSingleLineMode = false
        value.maximumNumberOfLines = 0
        value.cell?.wraps = true
        value.lineBreakMode = .byWordWrapping
        addSubview(value)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        guard header == nil else { return }
        let width = max(1, bounds.width - 20)
        let height = min(bounds.height - 4, ceil(value.sizeThatFits(NSSize(width: width, height: 4096)).height))
        value.place(10, (bounds.height - height) / 2, width, height)
    }
}

final class TableWidget: InlineContent, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private(set) var sheet: Sheet
    private let scroll = NSScrollView()
    private let grid = GridTable()
    private static let rowType = NSPasteboard.PasteboardType("com.virgileblais.Zirconia.table-row")
    private static let cellsType = NSPasteboard.PasteboardType(GridSelection.type)
    private let input = NSTextField()
    private let editorBox = Panel(fill: .textBackgroundColor, stroke: .keyboardFocusIndicatorColor)
    private enum Selection { case cell, row, column }
    private(set) var row = 0, col = 0
    private var selection: Selection?
    private var area: GridArea?
    private enum Tracking {
        case select
        case move(GridArea, Int, Int)
    }
    private var tracking: Tracking?
    fileprivate var trackingCells: Bool { tracking != nil }
    var isActive: Bool { selection != nil }
    private var editing: Selection?
    var onExit: (() -> Void)?
    var tableLink = ""
    var onNotice: ((String) -> Void)?
    private var gridWidth: CGFloat = 0
    private var sizing = TableSizing()
    private var resizing: (edge: TableSizing.Edge, start: NSPoint, size: CGFloat, fitted: Bool)?
    private var applying = false

    init(raw: String) throws {
        sheet = try Sheet.read(raw)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true
        fill = .page
        radius = 11
        stroke = .hairline
        grid.dataSource = self
        grid.delegate = self
        let header = GridHeaderView(frame: NSRect(x: 0, y: 0, width: 1, height: 31))
        header.menuForColumn = { [weak self] c in
            self?.select(-1, c)
            return self?.menuForSelection()
        }
        header.selectColumn = { [weak self] c, edit in self?.select(-1, c, edit: edit) }
        grid.headerView = header
        grid.rowHeight = 30
        grid.style = .plain
        grid.intercellSpacing = .zero
        grid.selectionHighlightStyle = .none
        grid.backgroundColor = .page
        grid.gridStyleMask = [.solidHorizontalGridLineMask, .solidVerticalGridLineMask]
        grid.gridColor = .hairline
        grid.allowsColumnReordering = true
        grid.registerForDraggedTypes([Self.rowType])
        grid.setDraggingSourceOperationMask(.move, forLocal: true)
        grid.setDraggingSourceOperationMask([], forLocal: false)
        grid.columnAutoresizingStyle = .noColumnAutoresizing
        grid.allowsColumnResizing = true
        grid.allowsMultipleSelection = false
        grid.setAccessibilityLabel("Markdown table")
        grid.widget = self
        grid.select = { [weak self] r, c, edit in self?.select(r, c, edit: edit) }
        grid.menuFor = { [weak self] r, c in
            if self?.area?.contains(r, c) != true { self?.select(r, c) }
            return self?.menuForSelection()
        }
        grid.onBlur = { [weak self] in
            if self?.editing == nil { self?.deactivate() }
        }
        grid.startTyping = { [weak self] event in self?.startEditing(typing: event.characters) }
        grid.key = { [weak self] code, shift in self?.handleKey(code, shift: shift) ?? false }
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.documentView = grid
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(positionInput), name: NSView.boundsDidChangeNotification,
            object: scroll.contentView)
        input.isEditable = true
        input.isSelectable = true
        input.isBordered = false
        input.focusRingType = .none
        input.drawsBackground = false
        input.font = .systemFont(ofSize: 13)
        input.cell?.isScrollable = true
        input.usesSingleLineMode = true
        input.delegate = self
        editorBox.addSubview(input)
        addSubview(scroll)
        buildColumns()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func buildColumns() {
        for column in grid.tableColumns { grid.removeTableColumn(column) }
        gridWidth = 0
        for i in -1..<sheet.headers.count {
            let column = NSTableColumn(identifier: .init(String(i)))
            let head = GridHeader(textCell: i < 0 ? "Row" : sheet.headers[i])
            head.dataIndex = i
            head.letter = i < 0 ? "" : NoteAnchor.column(i)
            column.headerCell = head
            column.minWidth = 48
            column.maxWidth = 4096
            column.width = i < 0 ? 120 : 135
            grid.addTableColumn(column)
        }
        grid.reloadData()
    }

    override func preferredSize(width: CGFloat) -> NSSize {
        let height = (0..<max(1, min(sheet.rows.count, 9))).reduce(CGFloat(33)) {
            $0 + (sizing[.row($1)] ?? 30)
        }
        return NSSize(width: width, height: min(560, height))
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        scroll.place(1, 1, w - 2, h - 2)
        if gridWidth != w {
            gridWidth = w
            let columns = CGFloat(sheet.headers.count)
            let gutter = sizing[.column(-1)] ?? min(156, max(104, floor(w * 0.2)))
            grid.tableColumns.first?.width = gutter
            let available = w - 2 - gutter
            let width = max(96, floor(available / columns))
            for (i, column) in grid.tableColumns.enumerated() where i > 0 {
                let standard = i == grid.tableColumns.count - 1 ? max(96, available - width * (columns - 1)) : width
                column.width = sizing[.column(i - 1)] ?? standard
            }
        }
        positionInput()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sheet.rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { sizing[.row(row)] ?? 30 }

    /// Share geometry between hit testing and cursor feedback. Include the
    /// cells as well as the header, even when the table has scrolled.
    private func borders(in view: NSView) -> [(TableSizing.Edge, NSRect)] {
        var borders: [(TableSizing.Edge, NSRect)] = []
        let visible = view.visibleRect
        let header = view as? NSTableHeaderView
        for i in grid.tableColumns.indices {
            let rect = header?.headerRect(ofColumn: i) ?? grid.rect(ofColumn: i)
            let edge = NSRect(x: rect.maxX - 4, y: visible.minY, width: 8, height: visible.height)
            if edge.intersects(visible) { borders.append((.column(i - 1), edge.intersection(visible))) }
        }
        if header == nil {
            let rows = grid.rows(in: visible)
            for i in rows.location..<rows.end {
                let rect = grid.rect(ofRow: i)
                let edge = NSRect(x: visible.minX, y: rect.maxY - 4, width: visible.width, height: 8)
                if edge.intersects(visible) { borders.append((.row(i), edge.intersection(visible))) }
            }
        }
        return borders
    }

    fileprivate func addResizeCursors(to view: NSView) {
        for (edge, rect) in borders(in: view) {
            switch edge {
            case .column: view.addCursorRect(rect, cursor: .columnResize)
            case .row: view.addCursorRect(rect, cursor: .rowResize)
            }
        }
    }

    fileprivate func beginResize(_ event: NSEvent, in view: NSView) -> Bool {
        resizing = nil
        let point = view.convert(event.locationInWindow, from: nil)
        guard let (edge, _) = borders(in: view).first(where: { $0.1.contains(point) }) else { return false }
        if editing != nil && window?.makeFirstResponder(grid) == false { return true }
        tracking = nil
        let size: CGFloat
        switch edge {
        case .column(let c): size = grid.tableColumns[c + 1].width
        case .row(let r): size = grid.rect(ofRow: r).height
        }
        resizing = (edge, event.locationInWindow, size, event.clickCount == 2)
        if event.clickCount == 2 { fit(edge) }
        return true
    }

    fileprivate func trackResize(_ event: NSEvent) -> Bool {
        guard let drag = resizing else { return false }
        let released = event.type == .leftMouseUp
        if released { resizing = nil }
        guard !drag.fitted else { return true }
        // Window coordinates remain stable as row views are retiled.
        let delta: CGFloat
        switch drag.edge {
        case .column: delta = event.locationInWindow.x - drag.start.x
        case .row: delta = drag.start.y - event.locationInWindow.y
        }
        if !released || delta != 0 || sizing[drag.edge] != nil {
            resize(drag.edge, to: drag.size + delta, final: released)
        }
        return true
    }

    private func refreshSizes(rows: IndexSet) {
        if !rows.isEmpty {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                grid.noteHeightOfRows(withIndexesChanged: rows)
            }
        }
        grid.tile()
        grid.headerView?.needsDisplay = true
        positionInput()
        window?.invalidateCursorRects(for: grid)
        if let header = grid.headerView { window?.invalidateCursorRects(for: header) }
    }

    private func resize(_ edge: TableSizing.Edge, to value: CGFloat, final: Bool = true) {
        sizing[edge] = value
        switch edge {
        case .column(let c):
            grid.tableColumns[c + 1].width = sizing[edge]!
            refreshSizes(rows: [])
        case .row(let r):
            refreshSizes(rows: IndexSet(integer: r))
            if final { onHeightChange?() }
        }
    }

    private func fit(_ edge: TableSizing.Edge) {
        switch edge {
        case .column(let c): resize(edge, to: TableSizing.fittedWidth(c, in: sheet))
        case .row(let r):
            resize(edge, to: TableSizing.fittedHeight(r, in: sheet, widths: grid.tableColumns.map(\.width)))
        }
    }

    private func fitAll() {
        for c in -1..<sheet.headers.count {
            let width = TableSizing.fittedWidth(c, in: sheet)
            sizing[.column(c)] = width
            grid.tableColumns[c + 1].width = width
        }
        let widths = grid.tableColumns.map(\.width)
        for r in sheet.rows.indices {
            sizing[.row(r)] = TableSizing.fittedHeight(r, in: sheet, widths: widths)
        }
        refreshSizes(rows: IndexSet(integersIn: sheet.rows.indices))
        onHeightChange?()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row r: Int) -> NSView? {
        guard let c = (tableColumn?.headerCell as? GridHeader)?.dataIndex, c >= -1, c < sheet.headers.count,
            sheet.rows.indices.contains(r)
        else { return nil }
        let id = NSUserInterfaceItemIdentifier("Cell")
        let cell = (grid.makeView(withIdentifier: id, owner: self) as? GridCell) ?? GridCell()
        cell.identifier = id
        let active =
            (selection == .row && r == row) || (selection == .column && c == col)
            || area?.contains(r, c) == true
        if c < 0 {
            let header = cell.header ?? GridHeader(textCell: "")
            header.stringValue = sheet.rowTitles[r]
            header.letter = String(r + 1)
            header.selected = active
            cell.header = header
            cell.toolTip = "Double-click to name row \(r + 1). Drag to move it."
            return cell
        }
        cell.header = nil
        let color = sheet.colors[r][c]
        cell.fill =
            active
            ? NSColor.zircon.withAlphaComponent(0.085)
            : color.isEmpty ? nil : NSColor.named(color).withAlphaComponent(0.14)
        cell.stroke = active && selection == .cell ? NSColor.labelColor.withAlphaComponent(0.55) : nil
        let value = sheet.values[r][c]
        cell.value.stringValue = value
        let mono = sheet.rows[r][c].hasPrefix("=")
        cell.value.font = TableSizing.valueFont(sheet.rows[r][c])
        cell.needsLayout = true
        cell.value.textColor =
            !color.isEmpty ? .named(color) : value.hasPrefix("#") && mono ? .systemRed : mono ? .zircon : .ink
        let a = sheet.alignment[c]
        cell.value.alignment = a.hasSuffix(":") ? (a.hasPrefix(":") ? .center : .right) : .left
        cell.toolTip = sheet.rows[r][c]
        return cell
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let c = grid.tableColumns.firstIndex(of: tableColumn), c > 0 else { return }
        if selection != .column || col != c - 1 { select(-1, c - 1) }
    }

    func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool
    {
        sheet.allowsColumnDrag(from: columnIndex, to: newColumnIndex)
    }

    func tableView(_ tableView: NSTableView, didDrag tableColumn: NSTableColumn) {
        guard let from = (tableColumn.headerCell as? GridHeader)?.dataIndex, from >= 0,
            let i = grid.tableColumns.firstIndex(of: tableColumn), i > 0, i - 1 != from
        else { return }
        // Commit once on release, even when the drag passed several columns.
        if !apply("moveColumn", atColumn: from, target: i - 1) {
            grid.moveColumn(i, toColumn: from + 1)
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard sheet.rows.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.rowType)
        return item
    }

    private func draggedRow(_ info: NSDraggingInfo) -> Int? {
        guard info.draggingSource as? NSTableView === grid,
            let value = info.draggingPasteboard.string(forType: Self.rowType)
        else { return nil }
        return Int(value)
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo,
        proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard let from = draggedRow(info) else { return [] }
        var gap = row
        if operation == .on && sheet.rows.indices.contains(row) {
            let y = grid.convert(info.draggingLocation, from: nil).y
            if y >= grid.rect(ofRow: row).midY { gap += 1 }
        }
        guard sheet.rowDestination(from: from, above: gap) != nil else { return [] }
        grid.setDropRow(gap, dropOperation: .above)
        return .move
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let from = draggedRow(info), let to = sheet.rowDestination(from: from, above: row) else { return false }
        return apply("moveRow", atRow: from, target: to)
    }

    func select(_ r: Int, _ c: Int, edit: Bool = false) {
        if window?.firstResponder !== grid, window?.makeFirstResponder(grid) == false { return }
        selection = r < 0 ? .column : c < 0 ? .row : .cell
        row = min(max(0, r), max(0, sheet.rows.count - 1))
        col = min(max(0, c), sheet.headers.count - 1)
        tracking = nil
        area = selection == .cell && !sheet.rows.isEmpty ? GridArea(row, col, to: row, col) : nil
        refreshSelection()
        if !sheet.rows.isEmpty && selection != .column { grid.scrollRowToVisible(row) }
        if selection != .row { grid.scrollColumnToVisible(col + 1) }
        if edit { startEditing() }
    }

    private func deactivate() {
        guard selection != nil else { return }
        selection = nil
        tracking = nil
        area = nil
        refreshSelection()
    }

    fileprivate func beginDrag(_ r: Int, _ c: Int, extend: Bool) {
        if let area, editing == nil {
            if extend {
                tracking = .select
                drag(to: r, c)
                return
            }
            if area.multiple && area.contains(r, c) {
                tracking = .move(area, r, c)
                return
            }
        }
        select(r, c)
        if selection == .cell { tracking = .select }
    }

    private func showArea(_ next: GridArea) {
        guard next != area else { return }
        area = next
        let visible = grid.visibleRect
        let rows = grid.rows(in: visible)
        if rows.length > 0 {
            grid.reloadData(
                forRowIndexes: IndexSet(integersIn: rows.location..<NSMaxRange(rows)),
                columnIndexes: grid.columnIndexes(in: visible))
        }
    }

    fileprivate func drag(to r: Int, _ c: Int) {
        guard let tracking else { return }
        let inside = sheet.rows.indices.contains(r) && sheet.headers.indices.contains(c)
        switch tracking {
        case .select:
            if inside { showArea(GridArea(row, col, to: r, c)) }
        case .move(let original, let startRow, let startCol):
            let target = original.shifted(rows: r - startRow, columns: c - startCol)
            let valid =
                target.top >= 0 && target.left >= 0 && target.bottom < sheet.rows.count
                && target.right < sheet.headers.count
            showArea(inside && valid ? target : original)
        }
    }

    fileprivate func endDrag(at r: Int, _ c: Int) {
        drag(to: r, c)
        defer { tracking = nil }
        guard case .move(let original, let startRow, let startCol) = tracking, let area else { return }
        if r == startRow && c == startCol {
            select(r, c)
        } else if area != original {
            if apply("moveCells", atRow: area.top, atColumn: area.left, area: original) {
                showArea(area)
            } else {
                showArea(original)
            }
        }
    }

    private func refreshSelection() {
        for (i, column) in grid.tableColumns.enumerated() {
            (column.headerCell as? GridHeader)?.selected = i == col + 1 && selection == .column
        }
        grid.headerView?.needsDisplay = true
        grid.reloadData()
    }

    @objc private func positionInput() {
        guard let editing else { return }
        let rect: NSRect
        if editing == .column, let header = grid.headerView {
            rect = convert(header.headerRect(ofColumn: col + 1), from: header)
        } else {
            rect = convert(grid.frameOfCell(atColumn: editing == .row ? 0 : col + 1, row: row), from: grid)
        }
        editorBox.frame = rect
        input.place(8, (rect.height - 20) / 2, rect.width - 16, 20)
    }

    private func startEditing(typing: String? = nil) {
        guard let selection, editing == nil else { return }
        if selection != .column && sheet.rows.isEmpty { apply("row") }
        guard selection == .column || sheet.rows.indices.contains(row) else { return }
        let initial: String
        let label: String
        switch selection {
        case .column:
            initial = sheet.headers[col]
            label = "Column name"
        case .row:
            initial = sheet.rowTitles[row]
            label = "Row name"
        case .cell:
            initial = sheet.rows[row][col]
            label = "Value or formula for \(address)"
        }
        editing = selection
        input.stringValue = typing ?? initial
        input.setAccessibilityLabel(label)
        // NSTableView manages its own row subviews and can discard a field
        // attached to one during selection or a reload. Keep it above the scroll view.
        addSubview(editorBox, positioned: .above, relativeTo: scroll)
        positionInput()
        guard window?.makeFirstResponder(input) == true else {
            editing = nil
            editorBox.removeFromSuperview()
            return
        }
        // makeFirstResponder already acquired the shared field editor.
        // Calling selectText here ends the same edit on modern AppKit.
        input.currentEditor()?.selectedRange =
            typing.map { NSRange(location: $0.units, length: 0) }
            ?? NSRange(location: 0, length: initial.units)
    }

    private var address: String { NoteAnchor.column(col) + String(row + 1) }

    func handleKey(_ code: UInt16, shift: Bool = false) -> Bool {
        guard let selection else { return false }
        if shift, let area, (123...126).contains(code) {
            let r = min(
                sheet.rows.count - 1, max(0, area.top + area.bottom - row + (code == 125 ? 1 : code == 126 ? -1 : 0)))
            let c = min(
                sheet.headers.count - 1, max(0, area.left + area.right - col + (code == 124 ? 1 : code == 123 ? -1 : 0))
            )
            showArea(GridArea(row, col, to: r, c))
            grid.scrollRowToVisible(r)
            grid.scrollColumnToVisible(c + 1)
            return true
        }
        switch code {
        case 36, 76, 48:
            let step: TableAdvance = code == 48 ? (shift ? .backtab : .tab) : .enter
            if selection == .column {
                advanceHeader(step)
            } else if selection == .row && step == .tab {
                select(row, 0)
            } else {
                advance(step)
            }
        case 120: startEditing()
        case 123: select(row, max(0, col - 1))
        case 124: select(row, min(sheet.headers.count - 1, col + 1))
        case 125: select(selection == .column ? 0 : row + 1, col)
        case 126: select(max(0, row - 1), col)
        case 51, 117:
            removeSelection()
        case 53:
            deactivate()
            onExit?()
        default: return false
        }
        return true
    }

    private func removeSelection() {
        switch selection {
        case .column where sheet.headers.count == 1:
            // A pipe table cannot have zero columns. Delete the block as
            // one ordinary, undoable note edit.
            deactivate()
            window?.makeFirstResponder(superview as? NoteTextView)
            onChange?("")
        case .column: apply("deleteColumn")
        case .row: apply("deleteRow")
        case .cell:
            if let area, apply("clearCells", atRow: area.top, atColumn: area.left, area: area) { showArea(area) }
        default: break
        }
    }

    private var gridSelection: GridSelection? {
        switch selection {
        case .row: return .row(row)
        case .column: return .column(col)
        case .cell: return area.map(GridSelection.cells)
        default: return nil
        }
    }
    var selectedValues: String { gridSelection?.text(in: sheet, formulas: false) ?? "" }

    func writeSelection(to board: NSPasteboard, cut: Bool) {
        guard let gridSelection, selection == .column || !sheet.rows.isEmpty else { return }
        let kind = gridSelection.kind
        let item = NSPasteboardItem()
        let raw = gridSelection.text(in: sheet, formulas: true)
        if cut && raw.utf8.count > 1_048_576 {
            onNotice?("Cut a smaller selection so it can be pasted back into the table.")
            return
        }
        // Other apps receive calculated values. Inside Zirconia preserve formulas,
        // empty cells, and which axis carries headings.
        guard item.setString(selectedValues, forType: .string),
            item.setPropertyList(["kind": kind, "text": raw], forType: Self.cellsType)
        else { return }
        board.clearContents()
        if board.writeObjects([item]) && cut { removeSelection() }
    }

    func paste(from board: NSPasteboard) {
        guard isActive else { return }
        let payload = board.propertyList(forType: Self.cellsType) as? [String: String]
        guard let value = payload?["text"] ?? board.string(forType: .string) else { return }
        let kind = payload?["kind"] ?? ""
        apply(
            "paste", value: value, op: kind, atRow: kind == "column" ? 0 : area?.top ?? row,
            atColumn: kind == "row" ? 0 : area?.left ?? col)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard let editing, !textView.hasMarkedText() else { return false }
        let step: TableAdvance?
        switch command {
        case #selector(NSResponder.insertNewline(_:)): step = .enter
        case #selector(NSResponder.insertTab(_:)): step = .tab
        case #selector(NSResponder.insertBacktab(_:)): step = .backtab
        case #selector(NSResponder.cancelOperation(_:)): step = nil
        default: return false
        }
        let value = textView.string
        // End field editing before reloading any rows. AppKit also calls
        // controlTextDidEndEditing on this path, so commit exactly once.
        self.editing = nil
        window?.makeFirstResponder(grid)
        editorBox.removeFromSuperview()
        guard let step else { return true }
        if editing == .column {
            advanceHeader(step, value: value)
        } else if editing == .row {
            if value != sheet.rowTitles[row] { apply("rowTitle", value: value) }
            switch step {
            case .enter: select(row, 0)
            case .tab: select(row, 0, edit: true)
            case .backtab: select(max(0, row - 1), -1, edit: true)
            }
        } else {
            advance(step, value: value)
        }
        return true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let editing else { return }
        let value = input.stringValue
        self.editing = nil
        editorBox.removeFromSuperview()
        deactivate()
        guard obj.userInfo?["NSTextMovement"] as? Int != NSTextMovement.cancel.rawValue else { return }
        if editing == .column {
            if value != sheet.headers[col] { apply("header", value: value) }
        } else if editing == .row {
            if sheet.rows.indices.contains(row), value != sheet.rowTitles[row] { apply("rowTitle", value: value) }
        } else if sheet.rows.indices.contains(row), value != sheet.rows[row][col] {
            apply("set", value: value)
        }
    }

    private func advanceHeader(_ step: TableAdvance, value: String? = nil) {
        do {
            var next = sheet
            if let value, value != next.headers[col] {
                next = try next.edit("header", row: 0, col: col, value: value)
            }
            switch step {
            case .enter:
                if next.rows.isEmpty { next = try next.edit("row", row: 0, col: col) }
                install(next, row: 0, col: col)
            case .tab:
                if col + 1 == next.headers.count { next = try next.edit("column", row: 0, col: col) }
                install(next, row: -1, col: col + 1, edit: value != nil)
            case .backtab:
                install(next, row: -1, col: max(0, col - 1), edit: value != nil)
            }
        } catch { onNotice?(error.localizedDescription) }
    }

    private func advance(_ step: TableAdvance, value: String? = nil) {
        do {
            let result = try sheet.advance(step, row: row, col: col, value: value)
            install(result.sheet, row: result.row, col: result.col, edit: value != nil && step != .enter)
        } catch { onNotice?(error.localizedDescription) }
    }

    private func install(_ next: Sheet, row r: Int, col c: Int, edit: Bool = false) {
        let changed = next.source != sheet.source
        let resized = next.headers.count != sheet.headers.count
        sheet = next
        if resized {
            buildColumns()
        } else {
            // Keep the user's column widths and AppKit's dragged column.
            for (i, column) in grid.tableColumns.dropFirst().enumerated() {
                guard let head = column.headerCell as? GridHeader else { continue }
                if head.dataIndex != i || head.stringValue != sheet.headers[i] {
                    head.dataIndex = i
                    head.stringValue = sheet.headers[i]
                    head.letter = NoteAnchor.column(i)
                }
            }
            grid.headerView?.needsDisplay = true
        }
        if isActive {
            select(r, c, edit: edit)
        } else {
            grid.reloadData()
        }
        if changed {
            needsLayout = true
            onChange?(next.source)
        }
    }

    @discardableResult
    func apply(
        _ action: String, value: String = "", op: String = "", color: String = "", atRow r: Int? = nil,
        atColumn c: Int? = nil, target: Int? = nil, area: GridArea? = nil
    ) -> Bool {
        guard !applying else { return false }
        applying = true
        defer { applying = false }
        do {
            let next = try sheet.edit(
                action, row: r ?? row, col: c ?? col, value: value, op: op, color: color, target: target, area: area)
            sizing.update(action, row: r ?? row, column: c ?? col, target: target)
            if action == "moveColumn" { gridWidth = 0 }
            if action == "moveRow", let target {
                install(next, row: target, col: -1)
            } else if action == "moveColumn", let target {
                install(next, row: -1, col: target)
            } else {
                let nextRow = action == "row" ? next.rows.count - 1 : r ?? row
                let nextColumn = action == "column" ? next.headers.count - 1 : c ?? col
                install(next, row: nextRow, col: nextColumn)
            }
            return true
        } catch {
            if let onNotice { onNotice(error.localizedDescription) } else { presentError(error) }
            return false
        }
    }

    override func jump(_ anchor: NoteAnchor) {
        guard case .grid(_, let r, let c) = anchor else { return }
        guard r != nil || c != nil else {
            deactivate()
            return
        }
        guard r.map(sheet.rows.indices.contains) ?? true, c.map(sheet.headers.indices.contains) ?? true else {
            onNotice?("That cell is outside this table.")
            return
        }
        select(r ?? -1, c ?? -1)
    }
    private func copy(_ fragment: String) {
        copyString("[[\(tableLink)&\(fragment)]]")
        onNotice?("Table link copied")
    }
    private func formatRule() {
        guard
            let input = prompt(
                "Conditional formatting",
                message:
                    "Color cells in column \(NoteAnchor.column(col)) when their calculated value meets this condition.",
                fields: [
                    PromptField("Condition", ">=", choices: [">=", ">", "<=", "<", "=", "!="]),
                    PromptField("Number", "10"),
                    PromptField("Color", "green", choices: NSColor.colors + ["red", "teal"]),
                ], accept: "Apply")
        else { return }
        apply("format", value: input[1], op: input[0], color: input[2])
    }
    func menuForSelection() -> NSMenu {
        let menu = NSMenu()
        if !sheet.rows.isEmpty || selection == .column {
            menu.entry("Cut", "scissors") { [weak self] in self?.grid.cut(nil) }
            menu.entry("Copy", "doc.on.doc") { [weak self] in self?.grid.copy(nil) }
        }
        menu.entry("Paste", "doc.on.clipboard") { [weak self] in self?.grid.paste(nil) }
        switch selection {
        case .row:
            menu.entry("Copy Row Link", "link") { [weak self] in
                if let self { self.copy("row=\(self.row + 1)") }
            }
        case .column:
            menu.entry("Copy Column Link", "link") { [weak self] in
                if let self { self.copy("col=\(NoteAnchor.column(self.col))") }
            }
        case .cell where !sheet.rows.isEmpty:
            menu.entry("Copy Cell Link", "link") { [weak self] in
                if let self { self.copy("cell=" + self.address) }
            }
            if row + 1 < sheet.rows.count || col + 1 < sheet.headers.count { menu.separator() }
            if row + 1 < sheet.rows.count {
                menu.entry("Fill Down", "arrow.down.to.line") { [weak self] in self?.apply("fill") }
            }
            if col + 1 < sheet.headers.count {
                menu.entry("Fill Right", "arrow.right.to.line") { [weak self] in self?.apply("fillRight") }
            }
        default: break
        }
        if menu.numberOfItems > 0 { menu.separator() }
        if sheet.rows.isEmpty {
            menu.entry("Insert Row", "plus") { [weak self] in self?.apply("row") }
        } else if selection != .column {
            let rows = selection == .row ? menu : menu.branch("Row", "rectangle.split.1x2")
            rows.entry("Fit Row to Contents", "arrow.up.and.down") { [weak self] in
                if let self { self.fit(.row(self.row)) }
            }
            rows.entry("Insert Row Above", "arrow.up") { [weak self] in self?.apply("insertRow") }
            rows.entry("Insert Row Below", "arrow.down") { [weak self] in
                if let self { self.apply("insertRow", atRow: self.row + 1) }
            }
            rows.entry("Delete Row", "trash") { [weak self] in self?.apply("deleteRow") }
        }
        if selection != .row {
            let columns = selection == .column ? menu : menu.branch("Column", "rectangle.split.2x1")
            columns.entry("Fit Column to Contents", "arrow.left.and.right") { [weak self] in
                if let self { self.fit(.column(self.col)) }
            }
            if sheet.rows.count > 1 {
                columns.entry("Sort Ascending", "arrow.up") { [weak self] in self?.apply("sort") }
                columns.entry("Sort Descending", "arrow.down") { [weak self] in self?.apply("sort", value: "desc") }
            }
            columns.entry("Conditional Formatting…", "paintpalette") { [weak self] in self?.formatRule() }
            if sheet.rules.contains(where: { $0.col == col }) {
                columns.entry("Clear Formatting Rules") { [weak self] in self?.apply("clear") }
            }
            columns.separator()
            columns.entry("Insert Column Left", "arrow.left") { [weak self] in self?.apply("insertColumn") }
            columns.entry("Insert Column Right", "arrow.right") { [weak self] in
                guard let self else { return }
                if self.col + 1 == self.sheet.headers.count {
                    self.apply("column")
                } else {
                    self.apply("insertColumn", atColumn: self.col + 1)
                }
            }
            if sheet.headers.count > 1 {
                columns.entry("Delete Column", "trash") { [weak self] in self?.apply("deleteColumn") }
            }
        }
        menu.separator()
        menu.entry("Fit Table to Contents", "arrow.up.left.and.arrow.down.right") { [weak self] in self?.fitAll() }
        menu.entry("Edit Markdown Source", "chevron.left.forwardslash.chevron.right") { [weak self] in
            self?.onSource?()
        }
        return menu
    }
}
