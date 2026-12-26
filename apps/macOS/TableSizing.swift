import AppKit
import ZirconiaCore
import ZirconiaEditor

/// Dimensions belong to the view. The gutter has column index -1, just
/// like the selection and editing paths in the table.
struct TableSizing {
    enum Edge: Hashable {
        case row(Int)
        case column(Int)

        func constrained(_ size: CGFloat) -> CGFloat {
            switch self {
            case .row: return min(4096, max(24, size.rounded()))
            case .column: return min(4096, max(48, size.rounded()))
            }
        }
    }

    private var overrides: [Edge: CGFloat] = [:]
    subscript(edge: Edge) -> CGFloat? {
        get { overrides[edge] }
        set { overrides[edge] = newValue.map(edge.constrained) }
    }

    static let headerFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)

    static func valueFont(_ raw: String) -> NSFont {
        raw.hasPrefix("=") ? .monospacedDigitSystemFont(ofSize: 13, weight: .medium) : .systemFont(ofSize: 13)
    }

    static func headerPadding(_ letter: String) -> CGFloat { max(34, 22 + 7 * CGFloat(letter.count)) }

    static func fittedWidth(_ column: Int, in sheet: Sheet) -> CGFloat {
        let header = column < 0 ? "Row" : sheet.headers[column]
        let letter = column < 0 ? "" : NoteAnchor.column(column)
        var width = header.size(withAttributes: [.font: headerFont]).width + headerPadding(letter)
        for row in sheet.rows.indices {
            let value = column < 0 ? sheet.rowTitles[row] : sheet.values[row][column]
            let font = column < 0 ? headerFont : valueFont(sheet.rows[row][column])
            let padding = column < 0 ? headerPadding(String(row + 1)) : 24
            width = max(width, value.size(withAttributes: [.font: font]).width + padding)
        }
        return Edge.column(column).constrained(ceil(width) + 2)
    }

    static func fittedHeight(_ row: Int, in sheet: Sheet, widths: [CGFloat]) -> CGFloat {
        var height: CGFloat = 26
        for column in sheet.headers.indices {
            let value = sheet.values[row][column]
            let width = max(1, widths[column + 1] - 22)
            let font = valueFont(sheet.rows[row][column])
            let bounds = value.boundingRect(
                with: NSSize(width: width, height: 4096), options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font])
            height = max(height, ceil(bounds.height) + 10)
        }
        return Edge.row(row).constrained(height)
    }

    /// Keep overrides with the corresponding row/column across structural
    /// edits. A single move can shift all intervening indices.
    mutating func update(_ action: String, row: Int, column: Int, target: Int?) {
        guard !overrides.isEmpty else { return }
        func remap(_ index: Int, from: Int, axis: String) -> Int? {
            switch action {
            case "insert" + axis: return index >= from ? index + 1 : index
            case "delete" + axis: return index == from ? nil : index > from ? index - 1 : index
            case "move" + axis:
                guard let target else { return index }
                if index == from { return target }
                if from < index && index <= target { return index - 1 }
                if target <= index && index < from { return index + 1 }
                return index
            default: return index
            }
        }
        var next = [Edge: CGFloat]()
        for (edge, size) in overrides {
            switch edge {
            case .row(let index):
                if let key = remap(index, from: row, axis: "Row") { next[.row(key)] = size }
            case .column(let index):
                if let key = remap(index, from: column, axis: "Column") { next[.column(key)] = size }
            }
        }
        overrides = next
    }
}
