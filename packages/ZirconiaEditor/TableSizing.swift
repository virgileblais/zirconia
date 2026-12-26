import Foundation

/// Dimensions belong to the view. The gutter has column index -1, just
/// like the selection and editing paths in the table.
package struct TableSizing: Equatable {
    package init() {}

    package enum Edge: Hashable {
        case row(Int)
        case column(Int)

        package func constrained(_ size: CGFloat) -> CGFloat {
            switch self {
            case .row: return min(4096, max(24, size.rounded()))
            case .column: return min(4096, max(48, size.rounded()))
            }
        }
    }

    package private(set) var overrides: [Edge: CGFloat] = [:]
    package subscript(edge: Edge) -> CGFloat? {
        get { overrides[edge] }
        set { overrides[edge] = newValue.map(edge.constrained) }
    }

    /// Keep overrides with the corresponding row/column across structural
    /// edits. A single move can shift all intervening indices.
    package mutating func update(_ action: String, row: Int, column: Int, target: Int?) {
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
