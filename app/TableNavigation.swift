import Foundation

enum TableAdvance {
    case enter, tab, backtab
}

extension Sheet {
    func edit(
        _ action: String, row: Int, col: Int, value: String = "", op: String = "", color: String = "",
        target: Int? = nil
    ) throws -> Sheet {
        var options: [String: Any] = [
            "action": action, "row": row, "col": col, "value": value, "op": op, "color": color,
        ]
        options["target"] = target
        return try Sheet.read(source, action: options)
    }

    // Compute the final Markdown first so committing a cell and inserting
    // a row are a single source edit, even if either operation fails.
    func advance(_ step: TableAdvance, row: Int, col: Int, value: String? = nil) throws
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
            if row + 1 == rows.count { next = try next.edit("row", row: row, col: col) }
            return (next, row + 1, 0)
        case .backtab:
            if col > 0 { return (next, row, col - 1) }
            if row > 0 { return (next, row - 1, headers.count - 1) }
            return (next, 0, 0)
        }
    }
}
