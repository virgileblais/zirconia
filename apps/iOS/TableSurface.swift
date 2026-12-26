import SwiftUI
import ZirconiaCore
import ZirconiaEditor

private final class SheetCell: UICollectionViewCell {
    private let value = UILabel()
    private let address = UILabel()
    private let tint = UIView()
    private let grip = UIView()
    private var isColumn = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(tint)
        contentView.addSubview(value)
        contentView.addSubview(address)
        contentView.addSubview(grip)
        grip.backgroundColor = .tertiaryLabel
        grip.layer.cornerRadius = 1
        grip.isUserInteractionEnabled = false
        layer.borderWidth = 0.25
        isAccessibilityElement = true
        address.textAlignment = .center
        address.textColor = .secondaryLabel
        value.numberOfLines = 0
        value.lineBreakMode = .byWordWrapping
        value.textColor = .ink
        tint.isUserInteractionEnabled = false
        contentView.clipsToBounds = true
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        let top: CGFloat = address.isHidden ? 0 : min(SheetMetrics.addressHeight, bounds.height / 3)
        address.frame = CGRect(x: 2, y: 3, width: max(0, bounds.width - 4), height: top)
        let inset = SheetMetrics.padding
        value.frame = CGRect(x: inset, y: top, width: max(0, bounds.width - inset * 2), height: bounds.height - top)
        tint.frame = bounds
        if !grip.isHidden {
            grip.frame =
                isColumn
                ? CGRect(x: bounds.width - 3, y: bounds.midY - 7, width: 2, height: 14)
                : CGRect(x: bounds.midX - 7, y: bounds.height - 3, width: 14, height: 2)
        }
    }
    func configure(_ sheet: Sheet, at index: IndexPath, selection: GridSelection?, editing: Bool, metrics: SheetMetrics)
    {
        let r = index.section - 1
        let c = index.item - 1
        let heading = r < 0 || c < 0
        isColumn = r < 0
        grip.isHidden = !editing || !heading || (r < 0 && c < 0)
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
        value.font = heading ? metrics.heading : metrics.body
        address.font = metrics.address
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
    var sizing = TableSizing()
    var selection: GridSelection?
    var reveal = 0
    var onResize: ((TableSizing) -> Void)?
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
    private var metrics = SheetMetrics()
    private var data: TableSurface
    private var sheet: Sheet { data.sheet }
    private var editor: GridSession? { data.editor }
    private var lastReveal: Int?
    private var gridDrag: (row: Int, col: Int, move: Bool)?
    private var highlight: GridSelection?
    private lazy var resizeGesture = UIPanGestureRecognizer(target: self, action: #selector(resize))
    private lazy var fitGesture = UITapGestureRecognizer(target: self, action: #selector(fitBorder))
    private var resizeStart: (edge: TableSizing.Edge, point: CGPoint, length: CGFloat)?
    private let guide = UIView()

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
            drag.delegate = self
            addGestureRecognizer(drag)
        }
        if editor != nil || data.onResize != nil {
            fitGesture.numberOfTapsRequired = 2
            fitGesture.delegate = self
            addGestureRecognizer(fitGesture)
            tap.require(toFail: fitGesture)
            resizeGesture.maximumNumberOfTouches = 1
            resizeGesture.delegate = self
            addGestureRecognizer(resizeGesture)
            panGestureRecognizer.require(toFail: resizeGesture)
            guide.isUserInteractionEnabled = false
            guide.backgroundColor = .azure
            guide.layer.zPosition = 10
        }
        update(data)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        editor?.viewport = bounds.size
    }

    func update(_ next: TableSurface) {
        metrics = SheetMetrics()
        let changed = next.sheet.source != sheet.source
        data = next
        grid.configure(
            rows: sheet.rows.count, columns: sheet.headers.count, editing: editor != nil,
            named: sheet.rowTitles.contains { !$0.isEmpty }, sizing: next.sizing)
        if changed { reloadData() }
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
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === resizeGesture, let start = resizeStart else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let delta = resizeGesture.translation(in: window)
        switch start.edge {
        case .row: return abs(delta.y) >= abs(delta.x)
        case .column: return abs(delta.x) >= abs(delta.y)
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
            x: c < 0 ? bounds.minX : grid.horizontal.start(c),
            y: r < 0 ? bounds.minY : grid.vertical.start(r),
            width: grid.gutter + (c < 0 ? 0 : grid.horizontal.length(c)),
            height: grid.header + (r < 0 ? 0 : grid.vertical.length(r)))
        scrollRectToVisible(frame, animated: window != nil && !UIAccessibility.isReduceMotionEnabled)
    }
    private func refresh() {
        for case let cell as SheetCell in visibleCells {
            guard let path = indexPath(for: cell), path.section <= sheet.rows.count,
                path.item <= sheet.headers.count
            else { continue }
            cell.configure(
                sheet, at: path, selection: highlight ?? data.selection, editing: editor != nil, metrics: metrics)
        }
    }
    func numberOfSections(in collectionView: UICollectionView) -> Int { sheet.rows.count + 1 }
    func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sheet.headers.count + 1
    }
    func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier: "cell", for: path) as! SheetCell
        cell.configure(
            sheet, at: path, selection: highlight ?? data.selection, editing: editor != nil, metrics: metrics)
        cell.accessibilityCustomActions = actions(for: path)
        return cell
    }

    private func actions(for path: IndexPath) -> [UIAccessibilityCustomAction]? {
        let column = path.section == 0
        guard column != (path.item == 0) else { return nil }
        let edge: TableSizing.Edge = column ? .column(path.item - 1) : .row(path.section - 1)
        let fit = UIAccessibilityCustomAction(name: column ? "Fit Column to Contents" : "Fit Row to Contents") {
            [weak self] _ in
            guard let self else { return false }
            self.fit(edge)
            return true
        }
        func resize(_ name: String, _ change: CGFloat) -> UIAccessibilityCustomAction {
            UIAccessibilityCustomAction(name: name) { [weak self] _ in
                guard let self else { return false }
                let original = self.grid.size(of: edge)
                let size = SheetMetrics.constrained(original + change, edge: edge, viewport: self.bounds.size)
                guard size != original else { return false }
                var next = self.grid.sizing
                next[edge] = size
                self.apply(next)
                return true
            }
        }
        return [
            fit, resize(column ? "Widen Column" : "Increase Row Height", 20),
            resize(column ? "Narrow Column" : "Decrease Row Height", -20),
        ]
    }

    private func apply(_ sizes: TableSizing) {
        if let editor { editor.sizing = sizes } else { data.onResize?(sizes) }
    }

    private func cell(at point: CGPoint) -> (row: Int, col: Int)? {
        let header = point.y < bounds.minY + grid.header
        let title = point.x < bounds.minX + grid.gutter
        let r = header ? -1 : grid.vertical.index(at: point.y - grid.header)
        let c = title ? -1 : grid.horizontal.index(at: point.x - grid.gutter)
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

extension SheetCollection: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let edge = grid.border(at: touch.location(in: self), in: bounds, precise: touch.type != .direct)
        if recognizer === fitGesture { return edge != nil }
        if recognizer === resizeGesture {
            // Use the initial touch. By the time UIKit recognizes a pan,
            // the finger has usually left the divider.
            resizeStart = edge.map { ($0, touch.location(in: window), grid.size(of: $0)) }
            return edge != nil
        }
        if recognizer is UILongPressGestureRecognizer { return edge == nil }
        return true
    }

    @objc private func fitBorder(_ gesture: UITapGestureRecognizer) {
        guard let edge = grid.border(at: gesture.location(in: self), in: bounds, precise: false) else { return }
        fit(edge)
    }

    private func fit(_ edge: TableSizing.Edge) {
        if let editor {
            editor.fit(edge)
        } else {
            let fitted = metrics.fitting(edge, in: sheet, sizing: data.sizing, viewport: bounds.size, editing: false)
            data.onResize?(fitted)
        }
    }

    @objc private func resize(_ gesture: UIPanGestureRecognizer) {
        guard let start = resizeStart else { return }
        switch gesture.state {
        case .began:
            guard editor?.commit() != false else {
                resizeStart = nil
                return
            }
            editor?.focus = false
            addSubview(guide)
        case .changed, .ended: break
        case .cancelled, .failed:
            grid.resize(start.edge, to: data.sizing[start.edge])
            guide.removeFromSuperview()
            resizeStart = nil
            return
        default: return
        }
        let point = gesture.location(in: window)
        let delta: CGFloat
        switch start.edge {
        case .row: delta = point.y - start.point.y
        case .column: delta = point.x - start.point.x
        }
        let size = SheetMetrics.constrained(start.length + delta, edge: start.edge, viewport: bounds.size)
        grid.resize(start.edge, to: size)
        layoutIfNeeded()
        switch start.edge {
        case .row(let r):
            let bottom = r < 0 ? bounds.minY + grid.header : grid.header + grid.vertical.start(r + 1)
            guide.frame = CGRect(x: bounds.minX, y: bottom - 1, width: bounds.width, height: 2)
        case .column(let c):
            let right = c < 0 ? bounds.minX + grid.gutter : grid.gutter + grid.horizontal.start(c + 1)
            guide.frame = CGRect(x: right - 1, y: bounds.minY, width: 2, height: bounds.height)
        }
        if gesture.state == .ended {
            apply(grid.sizing)
            guide.removeFromSuperview()
            resizeStart = nil
        }
    }
}
