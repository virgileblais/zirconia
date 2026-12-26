import AppKit
import ZirconiaCore
import ZirconiaEditor

extension TableSizing {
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
}
