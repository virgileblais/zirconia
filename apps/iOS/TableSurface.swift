import SwiftUI
import ZirconiaCore
import ZirconiaEditor

/// Geometry is arithmetic. Only the visible rectangle and the pinned
/// headers need layout attributes, even for a very wide table.
private final class SheetLayout: UICollectionViewLayout {
    var columns = 1
    var rows = 0
    var gutter: CGFloat = 48
    var height: CGFloat = 44
    var editing = false
    var header: CGFloat { editing ? height + 10 : height }
    var width: CGFloat {
        let available = max(0, (collectionView?.bounds.width ?? 0) - gutter)
        return max(editing ? 108 : 100, available / CGFloat(max(1, columns)))
    }
    override var collectionViewContentSize: CGSize {
        CGSize(width: gutter + CGFloat(columns) * width, height: header + CGFloat(rows) * height)
    }
    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool { true }
    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        let r = path.section
        let c = path.item
        let attr = UICollectionViewLayoutAttributes(forCellWith: path)
        let origin = collectionView?.bounds.origin ?? .zero
        attr.frame = CGRect(
            x: c == 0 ? max(0, origin.x) : gutter + CGFloat(c - 1) * width,
            y: r == 0 ? max(0, origin.y) : header + CGFloat(r - 1) * height,
            width: c == 0 ? gutter : width, height: r == 0 ? header : height)
        attr.zIndex = (r == 0 ? 2 : 0) + (c == 0 ? 1 : 0)
        return attr
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        func span(_ lower: CGFloat, _ upper: CGFloat, length: CGFloat, count: Int, first: Bool) -> [Int] {
            let start = max(0, min(count, Int(floor(lower / length))))
            let end = min(count, max(start, Int(ceil(upper / length))))
            return (first ? [0] : []) + (start..<end).map { $0 + 1 }
        }
        let rr = span(rect.minY - header, rect.maxY - header, length: height, count: rows, first: true)
        let cc = span(rect.minX - gutter, rect.maxX - gutter, length: width, count: columns, first: gutter > 0)
        return rr.flatMap { r in
            cc.compactMap { c in layoutAttributesForItem(at: IndexPath(item: c, section: r)) }
        }
    }
}

private final class SheetCell: UICollectionViewCell {
    private let value = UILabel()
    private let address = UILabel()
    private let tint = UIView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(tint)
        contentView.addSubview(value)
        contentView.addSubview(address)
        layer.borderWidth = 0.25
        isAccessibilityElement = true
        address.textAlignment = .center
        address.font = .preferredFont(forTextStyle: .caption2)
        address.textColor = .secondaryLabel
        value.minimumScaleFactor = 0.76
        value.adjustsFontSizeToFitWidth = true
        value.textColor = .ink
        tint.isUserInteractionEnabled = false
        contentView.clipsToBounds = true
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        let top: CGFloat = address.isHidden ? 0 : min(19, bounds.height / 3)
        address.frame = CGRect(x: 2, y: 3, width: max(0, bounds.width - 4), height: top)
        value.frame = CGRect(x: 9, y: top, width: max(0, bounds.width - 18), height: bounds.height - top)
        tint.frame = bounds
    }
    func configure(_ sheet: Sheet, at index: IndexPath, selection: GridSelection?, editing: Bool) {
        let r = index.section - 1
        let c = index.item - 1
        let heading = r < 0 || c < 0
        let chosen = selection?.contains(r, c) == true
        var color = UIColor.clear
        var name = ""
        var align = NSTextAlignment.center
        var letter = ""
        var text = ""
        if r < 0 && c < 0 {
            name = "Row"
            text = "№"
        } else if c < 0 {
            name = "Row \(r + 1)"
            text = sheet.rowTitles[r].isEmpty ? String(r + 1) : sheet.rowTitles[r]
            if editing && !sheet.rowTitles[r].isEmpty { letter = String(r + 1) }
        } else {
            let column = NoteAnchor.column(c)
            let alignment = sheet.alignment[c]
            align = alignment.hasSuffix(":") ? (alignment.hasPrefix(":") ? .center : .right) : .left
            if r < 0 {
                name = "Column \(column)"
                text = sheet.headers[c]
                if editing {
                    letter = column
                    align = .center
                }
            } else {
                name = column + String(r + 1)
                text = sheet.values[r][c]
                if !sheet.colors[r][c].isEmpty { color = .named(sheet.colors[r][c]).withAlphaComponent(0.17) }
            }
        }
        value.text = text
        value.textAlignment = align
        let normal = UIFont.preferredFont(forTextStyle: .subheadline)
        value.font = .monospacedDigitSystemFont(ofSize: normal.pointSize, weight: heading ? .semibold : .regular)
        address.text = letter
        address.isHidden = letter.isEmpty
        accessibilityIdentifier = (editing ? "grid." : "inline.") + name
        accessibilityLabel = name
        accessibilityValue = text
        accessibilityTraits = chosen ? [.selected, .button] : .button
        let accent = UIColor.azure
        backgroundColor = heading ? .subtle : .page
        tint.backgroundColor = chosen ? accent.withAlphaComponent(heading ? 0.22 : 0.10) : color
        layer.borderWidth = chosen ? 1.25 : 0.25
        layer.borderColor = (chosen ? accent : UIColor.separator).resolvedColor(with: traitCollection).cgColor
        setNeedsLayout()
    }
}

struct TableSurface: UIViewRepresentable {
    let sheet: Sheet
    var editor: GridSession?
    var selection: GridSelection?
    var reveal = 0
    var open: ((Int, Int) -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var style
    func makeUIView(context: Context) -> SheetCollection { SheetCollection(self) }
    func updateUIView(_ view: SheetCollection, context: Context) {
        _ = (typeSize, style)
        view.update(self)
    }
}

final class SheetCollection: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let grid = SheetLayout()
    private var data: TableSurface
    private var sheet: Sheet { data.sheet }
    private var editor: GridSession? { data.editor }
    private var lastReveal: Int?
    private var gridDrag: (row: Int, col: Int, move: Bool)?
    private var highlight: GridSelection?

    init(_ data: TableSurface) {
        self.data = data
        super.init(frame: .zero, collectionViewLayout: grid)
        backgroundColor = .page
        keyboardDismissMode = .interactive
        contentInsetAdjustmentBehavior = .never
        register(SheetCell.self, forCellWithReuseIdentifier: "cell")
        dataSource = self
        delegate = self
        allowsSelection = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(activateCell))
        addGestureRecognizer(tap)
        if editor != nil {
            let drag = UILongPressGestureRecognizer(target: self, action: #selector(track))
            drag.minimumPressDuration = 0.3
            addGestureRecognizer(drag)
        }
        update(data)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ next: TableSurface) {
        let changed = next.sheet.source != sheet.source
        data = next
        let height = max(
            editor == nil ? 40 : 44, ceil(UIFont.preferredFont(forTextStyle: .subheadline).lineHeight) + 17)
        let needsLayout = grid.height != height
        grid.height = height
        grid.editing = editor != nil
        grid.columns = sheet.headers.count
        grid.rows = sheet.rows.count
        let named = sheet.rowTitles.contains { !$0.isEmpty }
        grid.gutter = named ? 95 : editor == nil ? 0 : 54
        if changed || needsLayout {
            grid.invalidateLayout()
            reloadData()
        }
        refresh()
        if let editor, !editor.focus, window != nil, !isFirstResponder {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.editor?.focus == false else { return }
                self.becomeFirstResponder()
            }
        }
        if lastReveal != next.reveal {
            lastReveal = next.reveal
            DispatchQueue.main.async { [weak self] in self?.revealSelection() }
        }
    }
    override var canBecomeFirstResponder: Bool { editor != nil }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, let editor, !editor.focus { becomeFirstResponder() }
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let editor, let key = presses.first?.key else {
            super.pressesBegan(presses, with: event)
            return
        }
        let shift = key.modifierFlags.contains(.shift)
        let command = key.modifierFlags.contains(.command)
        switch key.keyCode {
        case .keyboardUpArrow: editor.arrow(dx: 0, dy: -1, extend: shift)
        case .keyboardDownArrow: editor.arrow(dx: 0, dy: 1, extend: shift)
        case .keyboardLeftArrow: editor.arrow(dx: -1, dy: 0, extend: shift)
        case .keyboardRightArrow: editor.arrow(dx: 1, dy: 0, extend: shift)
        case .keyboardReturnOrEnter: editor.advance(.enter)
        case .keyboardTab: editor.advance(shift ? .backtab : .tab)
        case .keyboardEscape: editor.exit = true
        case .keyboardF2: editor.focus = true
        case .keyboardDeleteOrBackspace, .keyboardDeleteForward: editor.remove()
        case .keyboardC where command: editor.copy(cut: false)
        case .keyboardX where command: editor.copy(cut: true)
        case .keyboardV where command: editor.paste()
        case .keyboardZ where command: editor.history(redo: shift)
        default:
            guard !command, !key.modifierFlags.contains(.control), !key.characters.isEmpty,
                key.characters.rangeOfCharacter(from: .controlCharacters) == nil
            else {
                super.pressesBegan(presses, with: event)
                return
            }
            editor.draft = key.characters
            editor.focus = true
        }
    }
    private func revealSelection() {
        guard let chosen = data.selection, gridDrag == nil else { return }
        layoutIfNeeded()
        let r = editor?.cursor.row ?? chosen.row
        let c = editor?.cursor.col ?? chosen.col
        let frame = CGRect(
            x: CGFloat(c) * grid.width, y: CGFloat(r) * grid.height,
            width: grid.width + grid.gutter, height: grid.height + grid.header)
        scrollRectToVisible(frame, animated: window != nil && !UIAccessibility.isReduceMotionEnabled)
    }
    private func refresh() {
        for case let cell as SheetCell in visibleCells {
            guard let path = indexPath(for: cell), path.section <= sheet.rows.count,
                path.item <= sheet.headers.count
            else { continue }
            cell.configure(sheet, at: path, selection: highlight ?? data.selection, editing: editor != nil)
        }
    }
    func numberOfSections(in collectionView: UICollectionView) -> Int { sheet.rows.count + 1 }
    func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sheet.headers.count + 1
    }
    func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier: "cell", for: path) as! SheetCell
        cell.configure(sheet, at: path, selection: highlight ?? data.selection, editing: editor != nil)
        return cell
    }
    private func cell(at point: CGPoint) -> (row: Int, col: Int)? {
        let header = point.y < bounds.minY + grid.header
        let title = point.x < bounds.minX + grid.gutter
        let r = header ? -1 : Int(floor((point.y - grid.header) / grid.height))
        let c = title ? -1 : Int(floor((point.x - grid.gutter) / grid.width))
        guard r < sheet.rows.count, c < sheet.headers.count, r >= 0 || c >= 0 else { return nil }
        return (r, c)
    }

    @objc private func activateCell(_ gesture: UITapGestureRecognizer) {
        guard let (r, c) = cell(at: gesture.location(in: self)) else { return }
        if let editor {
            let repeatTap = editor.selection.contains(r, c) && r == editor.row && c == editor.col
            let editHeading = (r < 0 && editor.selection == .column(c)) || (c < 0 && editor.selection == .row(r))
            editor.select(
                row: r, col: c, edit: repeatTap || editHeading || editor.focus,
                extend: gesture.modifierFlags.contains(.shift))
        } else {
            data.open?(r, c)
        }
    }

    @objc private func track(_ gesture: UILongPressGestureRecognizer) {
        guard let editor else { return }
        let p = gesture.location(in: self)
        let target = cell(at: p)
        switch gesture.state {
        case .began:
            guard let (r, c) = target, editor.commit() else { return }
            let header = r < 0 || c < 0
            let move = header || (editor.selection.contains(r, c) && !editor.extending)
            if header || !move {
                editor.extending = false
                editor.select(row: r, col: c, scroll: false)
            }
            editor.focus = false
            gridDrag = (r, c, move)
            UISelectionFeedbackGenerator(view: self).selectionChanged()
        case .changed, .ended:
            defer {
                if gesture.state == .ended {
                    gridDrag = nil
                    highlight = nil
                    refresh()
                }
            }
            guard let old = gridDrag, let (r, c) = target else { return }
            if !old.move {
                if r >= 0 && c >= 0 { editor.select(row: r, col: c, extend: true, scroll: false) }
                return
            }
            let destination: (Int, Int)
            switch editor.selection {
            case .row where r >= 0:
                highlight = .row(r)
                destination = (r, 0)
            case .column where c >= 0:
                highlight = .column(c)
                destination = (0, c)
            case .cells(let area):
                let next = area.shifted(rows: r - old.row, columns: c - old.col)
                guard
                    next.top >= 0 && next.left >= 0 && next.bottom < sheet.rows.count
                        && next.right < sheet.headers.count
                else {
                    highlight = nil
                    refresh()
                    return
                }
                highlight = .cells(next)
                destination = (next.top, next.left)
            default: return
            }
            if gesture.state == .ended, highlight != editor.selection {
                editor.move(to: destination.0, destination.1)
            }
            refresh()
        case .cancelled, .failed:
            gridDrag = nil
            highlight = nil
            refresh()
        default: break
        }
    }
}
