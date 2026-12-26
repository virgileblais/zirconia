import SwiftUI
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

@MainActor @Observable final class GridSession: Identifiable {
    let id = UUID()
    let tab: NoteTab
    let buffer: NoteBuffer
    let start: Int
    let number: Int
    private(set) var sheet: Sheet
    private(set) var selection: GridSelection
    private(set) var anchor: (row: Int, col: Int)
    private(set) var cursor: (row: Int, col: Int)
    private var revision: Int
    private struct Version {
        let length: Int
        var dimensions: (before: TableSizing, after: TableSizing)?
    }
    private var versions: [Version]
    var sizing: TableSizing
    @ObservationIgnored var viewport = CGSize.zero
    private(set) var fitting = false
    private var step = 0
    var draft = ""
    var error: String?
    var extending = false
    var moving = false
    var rule = false
    var exit = false
    var focus = false
    var selectAll = false
    var reveal = 0
    var change = 0
    var message: String?
    var cols: Int { sheet.headers.count }
    var rows: Int { sheet.rows.count }
    var row: Int { selection.row }
    var col: Int { selection.col }
    var selectedArea: GridArea? {
        if case .cells(let area) = selection { return area }
        return nil
    }

    init(tab: NoteTab, buffer: NoteBuffer, block: Block, sheet document: Sheet, cell: (row: Int?, col: Int?)?) {
        let raw = buffer.source.slice(block.range)

        self.tab = tab
        self.buffer = buffer
        start = block.start
        number = buffer.commandModel.blocks.filter { $0.kind == "table" && $0.start < block.start }.count + 1
        sheet = document
        revision = buffer.revision
        sizing = tab.sizing(for: document, at: block.start)
        versions = [Version(length: raw.units)]
        let r = min(cell?.row ?? 0, max(0, document.rows.count - 1))
        let c = min(cell?.col ?? 0, max(0, document.headers.count - 1))
        anchor = (r, c)
        cursor = (r, c)
        if document.rows.isEmpty || (cell != nil && cell?.row == nil) {
            selection = .column(c)
        } else if cell != nil && cell?.col == nil {
            selection = .row(r)
        } else {
            selection = .cells(GridArea(r, c, to: r, c))
        }
        draft = current
    }
    var range: NSRange { NSRange(location: start, length: sheet.source.units) }
    var current: String {
        switch selection {
        case .column: return sheet.headers[col]
        case .row: return sheet.rowTitles[row]
        case .cells: return sheet.rows[row][col]
        }
    }
    var label: String {
        switch selection {
        case .row: return "Row \(row + 1)"
        case .column: return NoteAnchor.column(col)
        case .cells(let a):
            let first = NoteAnchor.column(a.left) + String(a.top + 1)
            return a.multiple ? first + "–" + NoteAnchor.column(a.right) + String(a.bottom + 1) : first
        }
    }
    var dirty: Bool { draft != current }
    var canUndo: Bool { dirty || (step > 0 && buffer.canUndo) }
    var canRedo: Bool { !dirty && step + 1 < versions.count && buffer.canRedo }
    private func check() throws {
        guard tab.buffer === buffer, buffer.revision == revision, buffer.source.slice(range) == sheet.source else {
            throw AppError("The note changed. Copy your edit and reopen the table.")
        }
    }
    private func adjusted(_ row: Int, _ col: Int) -> GridSelection {
        let r = min(max(0, row), max(0, rows - 1))
        let c = min(max(0, col), cols - 1)
        if row < 0 || rows == 0 { return .column(c) }
        if col < 0 { return .row(r) }
        return .cells(GridArea(r, c, to: r, c))
    }
    private func choose(_ next: GridSelection, extendingRange: Bool = false, scroll: Bool = true) {
        selection = next
        if !extendingRange {
            anchor = (next.row, next.col)
            cursor = anchor
        }
        draft = current
        if scroll { reveal += 1 }
    }
    func select(row r: Int, col c: Int, edit: Bool = false, extend: Bool = false, scroll: Bool = true) {
        guard commit() else { return }
        if moving && r >= 0 && c >= 0 {
            move(to: r, c)
            moving = false
            return
        }
        let next = adjusted(r, c)
        if extending || extend, selectedArea != nil, case .cells = next {
            cursor = (next.row, next.col)
            choose(
                .cells(GridArea(anchor.row, anchor.col, to: cursor.row, cursor.col)), extendingRange: true,
                scroll: scroll)
            focus = false
        } else {
            choose(next, scroll: scroll)
            extending = false
            focus = edit
            selectAll = edit
        }
    }
    func arrow(dx: Int, dy: Int, extend: Bool) {
        select(row: max(0, cursor.row + dy), col: max(0, cursor.col + dx), extend: extend)
    }
    func cancel() {
        draft = current
        extending = false
        moving = false
        focus = false
    }
    private func persist(_ next: Sheet, action: String = "", row: Int = 0, column: Int = 0, target: Int? = nil) throws {
        try check()
        guard next.source != sheet.source else { return }
        buffer.replace(range, with: next.source, select: NSRange(location: start, length: 0), reveal: false)
        revision = buffer.revision
        var version = Version(length: next.source.units)
        if rows != next.rows.count || cols != next.headers.count || action == "moveRow" || action == "moveColumn" {
            let before = sizing
            sizing.update(action, row: row, column: column, target: target)
            version.dimensions = (before, sizing)
        }
        sheet = next
        versions.removeSubrange((step + 1)..<versions.endIndex)
        versions.append(version)
        step += 1
        change += 1
    }
    func history(redo: Bool) {
        if dirty {
            cancel()
            return
        }
        guard redo ? canRedo : canUndo else { return }
        do {
            try check()
            let old = selection
            if redo {
                buffer.redo()
                step += 1
                if let sizes = versions[step].dimensions {
                    versions[step].dimensions?.before = sizing
                    sizing = sizes.after
                }
            } else {
                buffer.undo()
                if let sizes = versions[step].dimensions {
                    versions[step].dimensions?.after = sizing
                    sizing = sizes.before
                }
                step -= 1
            }
            revision = buffer.revision
            let raw = buffer.source.slice(NSRange(location: start, length: versions[step].length))
            sheet = try Sheet.read(raw)
            change += 1
            choose(adjusted(old.row, old.col))
        } catch { self.error = error.localizedDescription }
    }

    private func pending() throws -> Sheet {
        try check()
        guard dirty else { return sheet }
        let action: String
        switch selection {
        case .cells: action = "set"
        case .row: action = "rowTitle"
        case .column: action = "header"
        }
        return try sheet.edit(action, row: row, col: col, value: draft)
    }

    @discardableResult func commit() -> Bool {
        if !dirty { return true }
        do {
            try persist(pending())
            draft = current
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func advance(_ move: TableAdvance) {
        do {
            switch selection {
            case .cells:
                let next = try sheet.advance(move, row: row, col: col, value: draft)
                try persist(next.sheet, action: move == .enter ? "insertRow" : "", row: next.row)
                choose(adjusted(next.row, next.col))
            case .row:
                var next = try pending()
                switch move {
                case .enter:
                    next = try next.edit("insertRow", row: row + 1, col: 0)
                    try persist(next, action: "insertRow", row: row + 1)
                    choose(adjusted(row + 1, -1))
                case .tab, .backtab:
                    try persist(next)
                    choose(adjusted(row, 0))
                }
            case .column:
                var next = try pending()
                switch move {
                case .enter:
                    if rows == 0 { next = try next.edit("row", row: 0, col: col) }
                    try persist(next)
                    choose(adjusted(0, col))
                case .tab:
                    if col + 1 == cols { next = try next.edit("column", row: 0, col: col) }
                    let destination = col + 1
                    try persist(next)
                    choose(adjusted(-1, destination))
                case .backtab:
                    try persist(next)
                    choose(adjusted(-1, max(0, col - 1)))
                }
            }
            focus = true
            selectAll = true
            extending = false
            moving = false
        } catch { self.error = error.localizedDescription }
    }

    func apply(
        _ action: String, row r: Int? = nil, col c: Int? = nil, value: String = "", op: String = "",
        color: String = "", target: Int? = nil, area: GridArea? = nil
    ) {
        do {
            let old = selection
            let y = r ?? row
            let x = c ?? col
            let next = try pending().edit(
                action, row: y, col: x, value: value, op: op, color: color,
                target: target, area: area)
            try persist(next, action: action, row: y, column: x, target: target)
            switch action {
            case "moveColumn": choose(adjusted(-1, target ?? x))
            case "moveRow": choose(adjusted(target ?? y, -1))
            case "moveCells":
                if let area { choose(.cells(area.shifted(rows: y - area.top, columns: x - area.left))) }
            case "insertRow", "deleteRow": choose(adjusted(y, x))
            case "insertColumn", "deleteColumn": choose(adjusted(y, x))
            case "row": choose(adjusted(rows - 1, x))
            case "column": choose(adjusted(y, cols - 1))
            default: choose(old)
            }
            extending = false
            moving = false
            focus = false
        } catch { self.error = error.localizedDescription }
    }

    func fit(_ edge: TableSizing.Edge? = nil) {
        guard !fitting, commit() else { return }
        focus = false
        let metrics = SheetMetrics()
        let count: Int
        switch edge {
        case .row: count = cols
        case .column: count = rows
        case nil: count = rows * cols
        }
        if count < 2048 {
            sizing = metrics.fitting(edge, in: sheet, sizing: sizing, viewport: viewport)
            return
        }
        fitting = true
        Task { [sheet, sizing, revision, viewport] in
            defer { self.fitting = false }
            let result = await Task.detached(priority: .userInitiated) {
                metrics.fitting(edge, in: sheet, sizing: sizing, viewport: viewport)
            }.value
            guard revision == self.revision, sizing == self.sizing else { return }
            self.sizing = result
        }
    }

    func rememberSizes() {
        guard !removed, tab.buffer === buffer, buffer.revision == revision else { return }
        tab.tableSizes[start] = sizing.overrides.isEmpty ? nil : (sheet.source, sizing)
    }

    func move(to r: Int, _ c: Int) {
        switch selection {
        case .row where r >= 0: apply("moveRow", target: r)
        case .column where c >= 0: apply("moveColumn", target: c)
        case .cells(let area) where r >= 0 && c >= 0:
            apply("moveCells", row: r, col: c, area: area)
        default: break
        }
    }
    func remove() {
        switch selection {
        case .row: apply("deleteRow")
        case .column where cols == 1:
            do {
                try check()
                buffer.replace(range, with: "")
                removed = true
            } catch { self.error = error.localizedDescription }
        case .column: apply("deleteColumn")
        case .cells(let area): apply("clearCells", area: area)
        }
    }
    private(set) var removed = false
    func copyLink() {
        let link = "[[/\(tab.path.wikiComponent)#table=\(number)&\(selection.fragment)]]"
        UIPasteboard.general.string = link
        message = "Table link copied"
    }
    func copy(cut: Bool) {
        guard commit() else { return }
        let plain = selection.text(in: sheet, formulas: false)
        let raw = selection.text(in: sheet, formulas: true)
        if cut && raw.utf8.count > 1_048_576 {
            error = "Cut a smaller selection so it can be pasted back."
            return
        }
        let payload = ["kind": selection.kind, "text": raw]
        guard let data = try? PropertyListEncoder().encode(payload) else { return }
        let board = UIPasteboard.general
        let previous = board.changeCount
        board.items = [[UTType.utf8PlainText.identifier: plain, GridSelection.type: data]]
        guard board.changeCount != previous else {
            error = "Unable to copy these cells."
            return
        }
        if cut { remove() }
        message = cut ? "Cut \(label)" : "Copied \(label)"
    }
    func paste() {
        let board = UIPasteboard.general
        let payload = board.data(forPasteboardType: GridSelection.type).flatMap {
            try? PropertyListDecoder().decode([String: String].self, from: $0)
        }
        guard let value = payload?["text"] ?? board.string else { return }
        do {
            let next = try selection.paste(into: pending(), text: value, kind: payload?["kind"] ?? "")
            try persist(next)
            choose(selection)
            focus = false
        } catch { self.error = error.localizedDescription }
    }
}

extension NoteTab {
    func sizing(for sheet: Sheet, at start: Int) -> TableSizing {
        guard let saved = tableSizes[start], saved.source == sheet.source else { return TableSizing() }
        return saved.sizing
    }
}
