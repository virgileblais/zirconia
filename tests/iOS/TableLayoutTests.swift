import UIKit
import XCTest
import ZirconiaCore
import ZirconiaEditor

@testable import ZirconiaIOS

@MainActor
final class TableLayoutTests: XCTestCase {
    func testVariableSizesLocateTheRightCellAndVisibleRange() {
        let axis = SheetAxis(count: 6, standard: 100, overrides: [(3, 250), (-1, 70), (1, 48)])
        let starts: [CGFloat] = [0, 100, 148, 248, 498, 598, 698]
        for index in 0..<6 {
            XCTAssertEqual(axis.start(index), starts[index])
            XCTAssertEqual(axis.length(index), starts[index + 1] - starts[index])
            XCTAssertEqual(axis.index(at: starts[index]), index)
            XCTAssertEqual(axis.index(at: starts[index + 1] - 0.01), index)
        }
        XCTAssertEqual(axis.total, 698)
        XCTAssertEqual(axis.visible(from: -100, to: 0), 0..<0)
        XCTAssertEqual(axis.visible(from: -25, to: 148), 0..<2)
        XCTAssertEqual(axis.visible(from: 248, to: 470), 3..<4)
        XCTAssertEqual(axis.visible(from: 477, to: 599), 3..<6)
        XCTAssertTrue(axis.visible(from: 698, to: 950).isEmpty)
    }

    func testFitUsesWrappedLinesAndDisplayedFormulaResults() throws {
        let sheet = try Sheet.read(
            """
            | Material | Count |
            | --- | ---: |
            | A long description that wraps into several lines | =ROUND(123456.789/123456.789,2) |
            """)
        let viewport = CGSize(width: 402, height: 650)
        let metrics = SheetMetrics()
        var sizes = TableSizing()
        sizes[.column(0)] = 90
        sizes = metrics.fitting(.row(0), in: sheet, sizing: sizes, viewport: viewport)
        XCTAssertGreaterThan(try XCTUnwrap(sizes[.row(0)]), 60)
        XCTAssertEqual(sizes[.column(0)], 90)
        XCTAssertNil(sizes[.column(1)])
        let all = metrics.fitting(nil, in: sheet, sizing: sizes, viewport: viewport)
        XCTAssertGreaterThan(try XCTUnwrap(all[.column(0)]), 180)
        XCTAssertLessThan(try XCTUnwrap(all[.column(1)]), 160)
        XCTAssertLessThan(try XCTUnwrap(all[.row(0)]), try XCTUnwrap(sizes[.row(0)]))
        XCTAssertEqual(SheetMetrics.constrained(-2, edge: .row(1), viewport: viewport), 44)
        XCTAssertEqual(SheetMetrics.constrained(80_000, edge: .column(1), viewport: viewport), 4096)
    }

    func testLargeAxisOnlyReturnsVisibleRows() {
        let rows = SheetAxis(count: 1_000_000, standard: 44, overrides: [(3, 75), (999_999, 160)])
        XCTAssertEqual(rows.total, 44_000_147)
        XCTAssertEqual(rows.visible(from: 44_000_000, to: rows.total), 999_999..<1_000_000)
        XCTAssertEqual(rows.visible(from: 1_200_000, to: 1_201_000).count, 23)
        XCTAssertTrue(SheetAxis(count: 0, standard: 44).visible(from: 0, to: 800).isEmpty)
    }
}
