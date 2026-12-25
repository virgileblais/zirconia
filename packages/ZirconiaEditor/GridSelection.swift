import Foundation
import ZirconiaCore

/// Row and column headings belong to a clipboard payload only when the
/// selection includes the corresponding heading. Internal copies keep the
/// expression. Other apps get the displayed text.
package enum GridSelection: Equatable {
    case row(Int)
    case column(Int)
    case cells(GridArea)

    package static let type = "com.virgileblais.Zirconia.cells"
    package var kind: String {
        switch self {
        case .row: return "row"
        case .column: return "column"
        case .cells: return "cells"
        }
    }
    package var fragment: String {
        switch self {
        case .row(let i): return "row=\(i + 1)"
        case .column(let i): return "col=\(NoteAnchor.column(i))"
        case .cells(let area): return "cell=\(NoteAnchor.column(area.left))\(area.top + 1)"
        }
    }
    package var row: Int {
        switch self {
        case .row(let i): return i
        case .column: return 0
        case .cells(let area): return area.top
        }
    }
    package var col: Int {
        switch self {
        case .column(let i): return i
        case .row: return 0
        case .cells(let area): return area.left
        }
    }
    package func contains(_ row: Int, _ col: Int) -> Bool {
        switch self {
        case .row(let i): return row == i
        case .column(let i): return col == i
        case .cells(let area): return area.contains(row, col)
        }
    }

    package func text(in sheet: Sheet, formulas: Bool) -> String {
        let values = formulas ? sheet.rows : sheet.values
        switch self {
        case .row(let i) where values.indices.contains(i):
            return ([sheet.rowTitles[i]] + values[i]).joined(separator: "\t")
        case .column(let i) where sheet.headers.indices.contains(i):
            return ([sheet.headers[i]] + values.map { $0[i] }).joined(separator: "\n")
        case .cells(let area)
        where values.indices.contains(area.top) && values.indices.contains(area.bottom)
            && sheet.headers.indices.contains(area.left) && sheet.headers.indices.contains(area.right):
            return values[area.top...area.bottom].map { $0[area.left...area.right].joined(separator: "\t") }
                .joined(separator: "\n")
        default: return ""
        }
    }

    package func paste(into sheet: Sheet, text: String, kind: String) throws -> Sheet {
        let axis = ["column", "row", "cells"].contains(kind) ? kind : ""
        return try sheet.edit(
            "paste", row: axis == "column" ? 0 : row, col: axis == "row" ? 0 : col,
            value: text, op: axis)
    }
}
