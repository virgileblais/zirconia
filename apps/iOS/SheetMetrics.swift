import UIKit
import ZirconiaCore
import ZirconiaEditor

/// Use the same Dynamic Type fonts and insets for display and measurement.
struct SheetMetrics {
    static let padding: CGFloat = 9
    static let addressHeight: CGFloat = 19

    let heading: UIFont
    let body: UIFont
    let address: UIFont

    init() {
        let size = UIFont.preferredFont(forTextStyle: .subheadline).pointSize
        heading = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        body = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        address = .preferredFont(forTextStyle: .caption2)
    }

    static func standardWidth(_ width: CGFloat, gutter: CGFloat, columns: Int, editing: Bool) -> CGFloat {
        max(editing ? 108 : 100, (width - gutter) / CGFloat(max(1, columns)))
    }

    static func constrained(_ size: CGFloat, edge: TableSizing.Edge, viewport: CGSize) -> CGFloat {
        let value = edge.constrained(size)
        switch edge {
        case .column(-1): return min(value, max(54, floor(viewport.width * 0.45)))
        case .column: return value
        case .row(-1): return min(max(54, value), max(54, floor(viewport.height * 0.45)))
        case .row: return max(44, value)
        }
    }

    private func fittedWidth(_ column: Int, in sheet: Sheet) -> CGFloat {
        let labels = column < 0
        let title = labels ? "№" : sheet.headers[column]
        let key = labels ? String(sheet.rows.count) : NoteAnchor.column(column)
        var width = max(
            title.size(withAttributes: [.font: heading]).width, key.size(withAttributes: [.font: address]).width)
        let font = labels ? heading : body
        for row in sheet.rows.indices {
            let string = labels ? sheet.rowTitles[row] : sheet.values[row][column]
            width = max(width, string.size(withAttributes: [.font: font]).width)
        }
        return ceil(width) + Self.padding * 2 + 2
    }

    private func fittedHeight(_ row: Int, in sheet: Sheet, width: (Int) -> CGFloat) -> CGFloat {
        var height: CGFloat = row < 0 ? 54 : 44
        for column in -1..<sheet.headers.count {
            if column < 0 && (row < 0 || sheet.rowTitles[row].isEmpty) { continue }
            let header = column < 0 || row < 0
            let text = column < 0 ? sheet.rowTitles[row] : row < 0 ? sheet.headers[column] : sheet.values[row][column]
            let size = CGSize(width: max(1, width(column) - 2 * Self.padding), height: 4096)
            let rect = text.boundingRect(
                with: size, options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: header ? heading : body],
                context: nil)
            height = max(height, ceil(rect.height) + 12 + (header ? Self.addressHeight : 0))
        }
        return height
    }

    func fitting(
        _ edge: TableSizing.Edge?, in sheet: Sheet, sizing: TableSizing, viewport: CGSize, editing: Bool = true
    ) -> TableSizing {
        var next = sizing
        func set(_ edge: TableSizing.Edge, _ value: CGFloat) {
            next[edge] = Self.constrained(value, edge: edge, viewport: viewport)
        }
        if case .column(let c) = edge {
            if (-1..<sheet.headers.count).contains(c) { set(.column(c), fittedWidth(c, in: sheet)) }
            return next
        }
        if edge == nil {
            for c in -1..<sheet.headers.count { set(.column(c), fittedWidth(c, in: sheet)) }
        }
        // Fit columns first. Wrapped heights depend on the final widths.
        let named = sheet.rowTitles.contains { !$0.isEmpty }
        let gutter = !editing && !named ? 0 : next[.column(-1)] ?? (named ? 95 : 54)
        let standard = Self.standardWidth(
            viewport.width, gutter: gutter, columns: sheet.headers.count, editing: editing)
        func width(_ column: Int) -> CGFloat { column < 0 ? gutter : next[.column(column)] ?? standard }
        if case .row(let r) = edge {
            if (-1..<sheet.rows.count).contains(r) { set(.row(r), fittedHeight(r, in: sheet, width: width)) }
        } else {
            for r in -1..<sheet.rows.count { set(.row(r), fittedHeight(r, in: sheet, width: width)) }
        }
        return next
    }
}
