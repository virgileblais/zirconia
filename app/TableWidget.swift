import AppKit

private final class GridHeader: NSTableHeaderCell {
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
        let rect = NSRect(x: frame.minX + 11, y: frame.midY - 8, width: max(0, frame.width - 34), height: 17)
        stringValue.draw(
            in: rect,
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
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

private final class GridTable: NSTableView {
    var select: ((Int, Int, Bool) -> Void)?
    var menuFor: ((Int, Int) -> NSMenu?)?
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let row = row(at: p)
        let col = column(at: p)
        if row >= 0 && col >= 0 {
            window?.makeFirstResponder(self)
            select?(row, col - 1, event.clickCount == 2)
        } else {
            super.mouseDown(with: event)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        return menuFor?(row(at: p), column(at: p) - 1)
    }
    var key: ((UInt16) -> Bool)?
    var copyCells: (() -> String)?
    var pasteCells: ((String) -> Void)?
    var startTyping: ((NSEvent) -> Void)?
    @objc func copy(_ sender: Any?) {
        if let value = copyCells?() { copyString(value) }
    }
    @objc func paste(_ sender: Any?) {
        if let value = NSPasteboard.general.string(forType: .string) { pasteCells?(value) }
    }
    override func keyDown(with event: NSEvent) {
        if key?(event.keyCode) == true { return }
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
    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(value)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        value.place(10, (bounds.height - 17) / 2, bounds.width - 20, 18)
    }
}

final class TableWidget: InlineContent, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private(set) var sheet: Sheet
    private let scroll = NSScrollView()
    private let grid = GridTable()
    private let address = label("A1", 11.5, .semibold, .zircon)
    private let formula = NSTextField()
    private let fx = iconView("function", .secondaryLabelColor, 12)
    private let addRow = ActionButton("plus", title: " Row", tip: "Add a row", size: 11.5, color: .mutedInk)
    private let addColumn = ActionButton("plus", title: " Column", tip: "Add a column", size: 11.5, color: .mutedInk)
    private let actions = ActionButton("ellipsis.circle", tip: "Table actions")
    private let reveal = ActionButton(
        "chevron.left.forwardslash.chevron.right", tip: "Edit Markdown source", size: 12, color: .mutedInk)
    private let line = Panel(fill: .hairline)
    private(set) var row = 0, col = 0
    private var selection: String = "cell"
    var tableLink = ""
    var onNotice: ((String) -> Void)?
    private var gridWidth: CGFloat = 0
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
        grid.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 1, height: 31))
        grid.rowHeight = 30
        grid.style = .plain
        grid.intercellSpacing = .zero
        grid.selectionHighlightStyle = .none
        grid.backgroundColor = .page
        grid.gridStyleMask = [.solidHorizontalGridLineMask, .solidVerticalGridLineMask]
        grid.gridColor = .hairline
        grid.allowsColumnReordering = false
        grid.columnAutoresizingStyle = .noColumnAutoresizing
        grid.allowsColumnResizing = true
        grid.allowsMultipleSelection = false
        grid.setAccessibilityLabel("Markdown table")
        grid.select = { [weak self] r, c, edit in self?.select(r, c, edit: edit) }
        grid.menuFor = { [weak self] r, c in
            self?.select(r, c)
            return self?.menuForSelection()
        }
        grid.copyCells = { [weak self] in self?.selectedValues ?? "" }
        grid.pasteCells = { [weak self] in self?.apply("paste", value: $0) }
        grid.startTyping = { [weak self] event in
            guard let self, !self.sheet.rows.isEmpty else { return }
            self.select(self.row, self.col, edit: true)
            self.formula.currentEditor()?.keyDown(with: event)
        }
        grid.key = { [weak self] code in
            guard let self else { return false }
            switch code {
            case 36, 76: self.select(self.row, self.col, edit: true)
            case 123: self.select(self.row, max(0, self.col - 1))
            case 124, 48: self.select(self.row, min(self.sheet.headers.count - 1, self.col + 1))
            case 125: self.select(min(self.sheet.rows.count - 1, self.row + 1), self.col)
            case 126: self.select(max(0, self.row - 1), self.col)
            case 51, 117: self.apply("set")
            default: return false
            }
            return true
        }
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.documentView = grid
        formula.isBordered = false
        formula.focusRingType = .none
        formula.drawsBackground = false
        formula.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        formula.cell?.isScrollable = true
        formula.usesSingleLineMode = true
        formula.placeholderString = "Enter a value or formula"
        formula.delegate = self
        formula.setAccessibilityLabel("Selected cell value or formula")
        formula.target = self
        formula.action = #selector(commit)
        address.alignment = .center
        actions.run = { [weak self] in
            guard let self else { return }
            self.menuForSelection().show(below: self.actions)
        }
        reveal.run = { [weak self] in self?.onSource?() }
        addRow.run = { [weak self] in self?.apply("row") }
        addColumn.run = { [weak self] in self?.apply("column") }
        add(scroll, line, address, formula, fx, actions, addRow, addColumn, reveal)
        buildColumns()
        select(0, 0)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func buildColumns() {
        for column in grid.tableColumns { grid.removeTableColumn(column) }
        gridWidth = 0
        for i in -1..<sheet.headers.count {
            let column = NSTableColumn(identifier: .init(String(i)))
            let head = GridHeader(textCell: i < 0 ? "" : sheet.headers[i])
            head.letter = i < 0 ? "" : NoteAnchor.column(i)
            column.headerCell = head
            column.minWidth = i < 0 ? 38 : 95
            column.width = i < 0 ? 38 : 135
            if i < 0 { column.maxWidth = 38 }
            grid.addTableColumn(column)
        }
        grid.reloadData()
    }

    override func preferredSize(width: CGFloat) -> NSSize {
        NSSize(width: width, height: CGFloat(max(1, min(sheet.rows.count, 9))) * 30 + 70)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        scroll.place(1, 1, w - 2, h - 38)
        if gridWidth != w {
            gridWidth = w
            let columns = CGFloat(sheet.headers.count)
            let width = max(96, floor((w - 40) / columns))
            for (i, column) in grid.tableColumns.enumerated() where i > 0 {
                column.width = i == grid.tableColumns.count - 1 ? max(96, w - 40 - width * (columns - 1)) : width
            }
        }
        line.place(0, h - 37, w, 1)
        let y = h - 33
        address.place(3, y + 7, 44, 17)
        fx.place(46, y + 4, 16, 20)
        addColumn.isHidden = w < 450
        addRow.isHidden = w < 385
        let extra: CGFloat = w >= 450 ? 130 : w >= 385 ? 54 : 0
        formula.place(69, y + 5, w - 141 - extra, 20)
        addRow.place(w - 69 - extra, y, 54, 28)
        addColumn.place(w - 144, y, 75, 28)
        reveal.place(w - 66, y, 29, 28)
        actions.place(w - 35, y, 29, 28)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { sheet.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row r: Int) -> NSView? {
        guard let tableColumn, let c = Int(tableColumn.identifier.rawValue), c >= -1, c < sheet.headers.count,
            sheet.rows.indices.contains(r)
        else { return nil }
        let id = NSUserInterfaceItemIdentifier("Cell")
        let cell = (grid.makeView(withIdentifier: id, owner: self) as? GridCell) ?? GridCell()
        cell.identifier = id
        let active =
            (selection == "row" && r == row) || (selection == "col" && c == col)
            || (selection == "cell" && r == row && c == col)
        let color = c < 0 ? "" : sheet.colors[r][c]
        cell.fill =
            active
            ? NSColor.zircon.withAlphaComponent(0.085)
            : color.isEmpty ? nil : NSColor.named(color).withAlphaComponent(0.14)
        cell.stroke = active && selection == "cell" ? NSColor.labelColor.withAlphaComponent(0.55) : nil
        let value = c < 0 ? String(r + 1) : sheet.values[r][c]
        cell.value.stringValue = value
        let mono = c < 0 || (c >= 0 && sheet.rows[r][c].hasPrefix("="))
        cell.value.font =
            mono ? .monospacedDigitSystemFont(ofSize: c < 0 ? 11 : 13, weight: .medium) : .systemFont(ofSize: 13)
        cell.value.textColor =
            c < 0
            ? .secondaryLabelColor
            : !color.isEmpty ? .named(color) : value.hasPrefix("#") && mono ? .systemRed : mono ? .zircon : .ink
        if c < 0 {
            cell.value.alignment = .center
        } else {
            let a = sheet.alignment[c]
            cell.value.alignment = a.hasSuffix(":") ? (a.hasPrefix(":") ? .center : .right) : .left
        }
        cell.toolTip = c >= 0 ? sheet.rows[r][c] : nil
        return cell
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let c = Int(tableColumn.identifier.rawValue), c >= 0 else { return }
        select(-1, c)
        if let header = grid.headerView {
            let rect = header.headerRect(ofColumn: c + 1)
            menuForSelection().popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY), in: header)
        }
    }

    func select(_ r: Int, _ c: Int, edit: Bool = false) {
        selection = r < 0 ? "col" : c < 0 ? "row" : "cell"
        row = min(max(0, r), max(0, sheet.rows.count - 1))
        col = min(max(0, c), sheet.headers.count - 1)
        for (i, column) in grid.tableColumns.enumerated() {
            (column.headerCell as? GridHeader)?.selected = i == col + 1 && selection == "col"
        }
        grid.headerView?.needsDisplay = true
        grid.reloadData()
        if !sheet.rows.isEmpty { grid.scrollRowToVisible(row) }
        grid.scrollColumnToVisible(col + 1)
        address.stringValue = NoteAnchor.column(col) + String(row + 1)
        formula.stringValue = sheet.rows.isEmpty ? "" : sheet.rows[row][col]
        formula.isEnabled = !sheet.rows.isEmpty
        if edit && formula.isEnabled {
            window?.makeFirstResponder(formula)
            formula.selectText(nil)
        }
    }

    var selectedValues: String {
        guard sheet.rows.indices.contains(row) else { return "" }
        switch selection {
        case "row": return sheet.values[row].joined(separator: "\t")
        case "col": return sheet.values.map { $0[col] }.joined(separator: "\n")
        default: return sheet.values[row][col]
        }
    }
    private func copyGrid() {
        copyString(([sheet.headers] + sheet.values).map { $0.joined(separator: "\t") }.joined(separator: "\n"))
        onNotice?("Table values copied")
    }
    @objc private func commit() {
        guard !sheet.rows.isEmpty else { return }
        if formula.stringValue != sheet.rows[row][col] { apply("set", value: formula.stringValue) }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue {
            select(row, col)
        } else {
            commit()
        }
    }

    func apply(_ action: String, value: String = "", op: String = "", color: String = "") {
        guard !applying else { return }
        applying = true
        defer { applying = false }
        do {
            let next = try Sheet.read(
                sheet.source,
                action: ["action": action, "row": row, "col": col, "value": value, "op": op, "color": color])
            guard next.source != sheet.source else { return }
            let headerChanged = sheet.headers != next.headers
            sheet = next
            if headerChanged { buildColumns() }
            let r = action == "row" ? next.rows.count - 1 : row
            let c = action == "column" ? next.headers.count - 1 : col
            select(r, c)
            needsLayout = true
            onChange?(next.source)
        } catch {
            select(row, col)
            if let onNotice { onNotice(error.localizedDescription) } else { presentError(error) }
        }
    }

    override func jump(_ anchor: NoteAnchor) {
        guard case .grid(_, let r, let c) = anchor else { return }
        if (r ?? 0) >= sheet.rows.count || (c ?? 0) >= sheet.headers.count {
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
    private func menuForSelection() -> NSMenu {
        let m = NSMenu()
        m.entry("Edit \(address.stringValue)", "pencil") { [weak self] in
            if let self { self.select(self.row, self.col, edit: true) }
        }
        m.entry("Rename Column…", "textformat") { [weak self] in
            guard let self,
                let input = prompt("Rename column", fields: [PromptField("Heading", self.sheet.headers[self.col])])
            else { return }
            self.apply("header", value: input[0])
        }
        m.separator()
        m.entry("Sort Ascending", "arrow.up") { [weak self] in self?.apply("sort") }
        m.entry("Sort Descending", "arrow.down") { [weak self] in self?.apply("sort", value: "desc") }
        m.entry("Fill Down", "arrow.down.to.line") { [weak self] in self?.apply("fill") }
        m.entry("Fill Right", "arrow.right.to.line") { [weak self] in self?.apply("fillRight") }
        m.entry("Conditional Formatting…", "paintpalette") { [weak self] in self?.formatRule() }
        m.entry("Clear Column Rules") { [weak self] in self?.apply("clear") }
        m.separator()
        m.entry("Copy Selected Values", "doc.on.doc") { [weak self] in
            if let self { copyString(self.selectedValues) }
        }
        m.entry("Copy Table Values") { [weak self] in self?.copyGrid() }
        m.entry("Paste Cells", "doc.on.clipboard") { [weak self] in self?.grid.paste(nil) }
        m.separator()
        m.entry("Copy Cell Link", "link") { [weak self] in if let self { self.copy("cell=" + self.address.stringValue) }
        }
        m.entry("Copy Row Link") { [weak self] in if let self { self.copy("row=\(self.row+1)") } }
        m.entry("Copy Column Link") { [weak self] in if let self { self.copy("col=\(NoteAnchor.column(self.col))") } }
        m.separator()
        m.entry("Add Row", "plus") { [weak self] in self?.apply("row") }
        m.entry("Add Column", "plus") { [weak self] in self?.apply("column") }
        m.entry("Insert Row Above", "arrow.up") { [weak self] in self?.apply("insertRow") }
        m.entry("Insert Column Before", "arrow.left") { [weak self] in self?.apply("insertColumn") }
        m.entry("Delete Row", "trash") { [weak self] in self?.apply("deleteRow") }
        if sheet.headers.count > 1 { m.entry("Delete Column", "trash") { [weak self] in self?.apply("deleteColumn") } }
        m.entry("Edit Markdown Source", "chevron.left.forwardslash.chevron.right") { [weak self] in self?.onSource?() }
        return m
    }
}
