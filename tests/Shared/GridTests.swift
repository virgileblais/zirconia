import Foundation
import Testing
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

@Suite("Spreadsheet editing")
struct GridTests {
    private let source = """
        | Item | Count | Total |
        | --- | ---: | ---: |
        | Prism | 4 | =B1*2 |
        | Mirror | 6 | =B2*2 |
        """

    @Test func tableSizesFollowStructuralEdits() {
        var sizes = TableSizing()
        sizes[.column(-1)] = 95
        sizes[.column(1)] = 143
        sizes[.row(0)] = 66
        sizes[.row(2)] = 85
        sizes.update("insertColumn", row: 0, column: 1, target: nil)
        #expect(sizes[.column(1)] == nil)
        #expect(sizes[.column(2)] == 143)
        sizes.update("moveColumn", row: 0, column: 2, target: 0)
        #expect(sizes[.column(0)] == 143)
        #expect(sizes[.column(-1)] == 95)
        sizes.update("moveRow", row: 0, column: 0, target: 2)
        #expect(sizes[.row(1)] == 85)
        #expect(sizes[.row(2)] == 66)
        sizes.update("deleteRow", row: 1, column: 0, target: nil)
        #expect(sizes[.row(1)] == 66)
        #expect(sizes[.row(2)] == nil)
        #expect(sizes[.column(0)] == 143)
    }

    @Test func copyAndPasteRectanglesAndHeadings() throws {
        let sheet = try Sheet.read(source).edit("rowTitle", row: 0, col: 0, value: "A")
        let cells = GridSelection.cells(GridArea(1, 2, to: 0, 1))
        #expect(cells.text(in: sheet, formulas: false) == "4\t8\n6\t12")
        #expect(cells.text(in: sheet, formulas: true) == "4\t=B1*2\n6\t=B2*2")
        #expect(cells.fragment == "cell=B1")
        let row = GridSelection.row(0)
        let col = GridSelection.column(2)
        #expect(row.text(in: sheet, formulas: false) == "A\tPrism\t4\t8")
        #expect(col.text(in: sheet, formulas: true) == "Total\n=B1*2\n=B2*2")
        #expect(col.fragment == "col=C")
        let pasted = try cells.paste(into: sheet, text: col.text(in: sheet, formulas: true), kind: col.kind)
        #expect(pasted.headers[1] == "Total")
        #expect(pasted.rows[0][1] == "=B1*2")
        let expanded = try GridSelection.row(1).paste(into: sheet, text: "Name\t6\t7\t8\t9", kind: "row")
        #expect(expanded.rowTitles[1] == "Name")
        #expect(expanded.rows[1][3] == "9")
    }

    @Test func editingUpdatesMarkdownAndDependentFormulas() throws {
        let sheet = try Sheet.read(source)
        let (more, row, col) = try sheet.advance(.enter, row: 0, col: 1, value: "7")
        #expect(more.values[0][2] == "14")
        #expect(more.rows[2][2] == "=B3*2")
        #expect(row == 1 && col == 1)
        let next = try more.edit("set", row: 1, col: 1, value: "15").edit("fill", row: 0, col: 2)
            .edit("format", row: 0, col: 2, value: "20", op: ">", color: "green")
        #expect(next.values[1][2] == "30")
        #expect(next.colors[1][2] == "green")
        let other = try next.edit("moveColumn", row: 0, col: 1, target: 0)
        #expect(other.rows[1][2] == "=A2*2")
        #expect(try Sheet.read(other.source).values == other.values)
        let last = try other.advance(.tab, row: 1, col: 2)
        #expect(last.sheet.headers.count == 4 && last.col == 3)
    }
}
