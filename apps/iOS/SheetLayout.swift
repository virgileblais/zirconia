import UIKit
import ZirconiaEditor

/// A uniform axis needs no storage. Each resized cell adds one breakpoint
/// after the cell, so scrolling and hit testing only search the overrides.
struct SheetAxis {
    let count: Int
    private let standard: CGFloat
    private var stops: [(index: Int, position: CGFloat)] = [(0, 0)]

    init(count: Int, standard: CGFloat, overrides: [(Int, CGFloat)] = []) {
        self.count = count
        self.standard = standard
        var extra: CGFloat = 0
        for (index, length) in overrides.sorted(by: { $0.0 < $1.0 }) where index >= 0 && index < count {
            extra += length - standard
            stops.append((index + 1, CGFloat(index + 1) * standard + extra))
        }
    }

    private func lastStop(_ matches: (Int, CGFloat) -> Bool) -> Int {
        var low = 0
        var high = stops.count
        while low + 1 < high {
            let index = (low + high) / 2
            if matches(stops[index].index, stops[index].position) { low = index } else { high = index }
        }
        return low
    }

    func start(_ index: Int) -> CGFloat {
        let stop = stops[lastStop { i, _ in i <= index }]
        return stop.position + CGFloat(index - stop.index) * standard
    }
    func length(_ index: Int) -> CGFloat { start(index + 1) - start(index) }
    var total: CGFloat { start(count) }

    func index(at offset: CGFloat) -> Int {
        guard offset > 0 else { return 0 }
        if offset >= total { return count }
        let i = lastStop { _, x in x <= offset }
        let stop = stops[i]
        let limit = i + 1 < stops.count ? stops[i + 1].index - 1 : count
        return min(limit, stop.index + Int((offset - stop.position) / standard))
    }

    func visible(from low: CGFloat, to high: CGFloat) -> Range<Int> {
        guard high > 0, low < total, high > low else { return 0..<0 }
        let first = index(at: low)
        let last = index(at: high)
        return first..<min(count, start(last) < high ? last + 1 : last)
    }
}

/// Only visible cells and pinned headers need collection view attributes.
final class SheetLayout: UICollectionViewLayout {
    private(set) var horizontal = SheetAxis(count: 0, standard: 108)
    private(set) var vertical = SheetAxis(count: 0, standard: 44)
    private(set) var gutter: CGFloat = 0
    private(set) var header: CGFloat = 0
    private var rows = 0
    private var columns = 0
    private var editing = false
    private var named = false
    private var height: CGFloat = 44
    private var preparedWidth: CGFloat?
    private(set) var sizing = TableSizing()

    func configure(rows: Int, columns: Int, editing: Bool, named: Bool, sizing: TableSizing) {
        let height = max(editing ? 44 : 40, ceil(UIFont.preferredFont(forTextStyle: .subheadline).lineHeight) + 17)
        guard
            self.rows != rows || self.columns != columns || self.editing != editing || self.named != named
                || self.height != height || self.sizing != sizing
        else { return }
        self.rows = rows
        self.columns = columns
        self.editing = editing
        self.named = named
        self.height = height
        self.sizing = sizing
        preparedWidth = nil
        invalidateLayout()
    }

    override func prepare() {
        super.prepare()
        let width = collectionView?.bounds.width ?? 0
        guard width != preparedWidth else { return }
        preparedWidth = width
        gutter = !named && !editing ? 0 : sizing[.column(-1)] ?? (named ? 95 : 54)
        header = sizing[.row(-1)] ?? (editing ? height + 10 : height)
        let standard = SheetMetrics.standardWidth(width, gutter: gutter, columns: columns, editing: editing)
        var widths = [(Int, CGFloat)]()
        var heights = [(Int, CGFloat)]()
        for (edge, value) in sizing.overrides {
            switch edge {
            case .column(let c): widths.append((c, value))
            case .row(let r): heights.append((r, value))
            }
        }
        horizontal = SheetAxis(count: columns, standard: standard, overrides: widths)
        vertical = SheetAxis(count: rows, standard: height, overrides: heights)
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: gutter + horizontal.total, height: header + vertical.total)
    }
    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool { true }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        let r = path.section - 1
        let c = path.item - 1
        let attr = UICollectionViewLayoutAttributes(forCellWith: path)
        let origin = collectionView?.bounds.origin ?? .zero
        attr.frame = CGRect(
            x: c < 0 ? max(0, origin.x) : gutter + horizontal.start(c),
            y: r < 0 ? max(0, origin.y) : header + vertical.start(r),
            width: c < 0 ? gutter : horizontal.length(c), height: r < 0 ? header : vertical.length(r))
        attr.zIndex = (r < 0 ? 2 : 0) + (c < 0 ? 1 : 0)
        return attr
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let rr = vertical.visible(from: rect.minY - header, to: rect.maxY - header)
        let cc = horizontal.visible(from: rect.minX - gutter, to: rect.maxX - gutter)
        let visibleColumns = (gutter > 0 ? [0] : []) + cc.map { $0 + 1 }
        return ([0] + rr.map { $0 + 1 }).flatMap { r in
            visibleColumns.compactMap { c in layoutAttributesForItem(at: IndexPath(item: c, section: r)) }
        }
    }
}

extension SheetLayout {
    func border(at point: CGPoint, in bounds: CGRect, precise: Bool) -> TableSizing.Edge? {
        let left = max(0, bounds.minX) + gutter
        let top = max(0, bounds.minY) + header
        let radius: CGFloat = precise ? 5 : 10
        guard point.x <= horizontal.total + gutter + radius, point.y <= vertical.total + header + radius else {
            return nil
        }
        func closest(_ p: CGFloat, _ axis: SheetAxis, _ inset: CGFloat, _ pinned: CGFloat) -> (Int, CGFloat) {
            var result = (-1, abs(p - pinned))
            let index = axis.index(at: p - inset)
            for cell in [index - 1, index] where cell >= 0 && cell < axis.count {
                let end = inset + axis.start(cell + 1)
                if end > pinned, abs(end - p) < result.1 { result = (cell, abs(end - p)) }
            }
            return result
        }
        let (column, dx) = closest(point.x, horizontal, gutter, left)
        let (row, dy) = closest(point.y, vertical, header, top)
        // Wider handles in the headers. Leave most of each data cell for
        // selecting, moving ranges and scrolling with a finger.
        let body: CGFloat = precise ? 3 : 4
        let x = (column >= 0 || gutter > 0) && dx <= (point.y <= top ? radius : body)
        let y = dy <= (point.x <= left ? radius : body)
        if x && (!y || dx <= dy) { return .column(column) }
        return y ? .row(row) : nil
    }

    func size(of edge: TableSizing.Edge) -> CGFloat {
        switch edge {
        case .column(let c): return c < 0 ? gutter : horizontal.length(c)
        case .row(let r): return r < 0 ? header : vertical.length(r)
        }
    }

    func resize(_ edge: TableSizing.Edge, to length: CGFloat?) {
        guard sizing[edge] != length else { return }
        sizing[edge] = length
        preparedWidth = nil
        invalidateLayout()
    }
}
