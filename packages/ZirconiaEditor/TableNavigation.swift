import Foundation
import ZirconiaCore

package enum TableAdvance {
    case enter, tab, backtab
}

package struct GridArea: Equatable {
    package let top: Int
    package let left: Int
    package let bottom: Int
    package let right: Int

    package init(_ row: Int, _ col: Int, to endRow: Int, _ endCol: Int) {
        top = min(row, endRow)
        bottom = max(row, endRow)
        left = min(col, endCol)
        right = max(col, endCol)
    }
    package var indices: [Int] { [top, left, bottom, right] }
    package var multiple: Bool { top != bottom || left != right }
    package func contains(_ row: Int, _ col: Int) -> Bool {
        (top...bottom).contains(row) && (left...right).contains(col)
    }
    package func shifted(rows: Int, columns: Int) -> GridArea {
        GridArea(top + rows, left + columns, to: bottom + rows, right + columns)
    }
}

extension Sheet {
    // AppKit asks about -1 before it starts a drag. The first real column
    // is 1 because column 0 is the fixed row-number gutter.
    package func allowsColumnDrag(from source: Int, to destination: Int) -> Bool {
        let dataColumns = 1..<(headers.count + 1)
        return dataColumns.contains(source) && (destination == -1 || dataColumns.contains(destination))
    }

    // NSTableView proposes a gap before removal. The sheet expects the
    // moved row's index in the final Markdown order.
    package func rowDestination(from source: Int, above gap: Int) -> Int? {
        guard rows.indices.contains(source), (0...rows.count).contains(gap) else { return nil }
        let destination = gap > source ? gap - 1 : gap
        return destination == source ? nil : destination
    }

    package func edit(
        _ action: String, row: Int, col: Int, value: String = "", op: String = "", color: String = "",
        target: Int? = nil, area: GridArea? = nil
    ) throws -> Sheet {
        var options: [String: Any] = [
            "action": action, "row": row, "col": col, "value": value, "op": op, "color": color,
        ]
        options["target"] = target
        options["area"] = area?.indices
        return try Sheet.read(source, action: options)
    }

    // Compute the final Markdown first so committing a cell and inserting
    // a row are a single source edit, even if either operation fails.
    package func advance(_ step: TableAdvance, row: Int, col: Int, value: String? = nil) throws
        -> (sheet: Sheet, row: Int, col: Int)
    {
        guard headers.indices.contains(col), rows.indices.contains(row) || (rows.isEmpty && row == 0) else {
            throw AppError("Choose a cell inside the table.")
        }
        if rows.isEmpty { return (try edit("row", row: 0, col: col), 0, col) }
        var next = self
        if let value, value != rows[row][col] {
            next = try edit("set", row: row, col: col, value: value)
        }
        switch step {
        case .enter:
            return (try next.edit("insertRow", row: row + 1, col: col), row + 1, col)
        case .tab:
            if col + 1 < headers.count { return (next, row, col + 1) }
            return (try next.edit("column", row: row, col: col), row, col + 1)
        case .backtab:
            if col > 0 { return (next, row, col - 1) }
            if row > 0 { return (next, row - 1, headers.count - 1) }
            return (next, 0, 0)
        }
    }
}
