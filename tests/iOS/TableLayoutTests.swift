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

    func testLargeAxisOnlyReturnsVisibleRows() {
        let rows = SheetAxis(count: 1_000_000, standard: 44, overrides: [(3, 75), (999_999, 160)])
        XCTAssertEqual(rows.total, 44_000_147)
        XCTAssertEqual(rows.visible(from: 44_000_000, to: rows.total), 999_999..<1_000_000)
        XCTAssertEqual(rows.visible(from: 1_200_000, to: 1_201_000).count, 23)
        XCTAssertTrue(SheetAxis(count: 0, standard: 44).visible(from: 0, to: 800).isEmpty)
    }
}
