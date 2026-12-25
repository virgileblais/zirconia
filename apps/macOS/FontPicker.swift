import AppKit

// Query installed faces only when the picker opens. Resolve preview fonts
// lazily for visible rows, even with very large personal font collections.
final class FontPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let search = NSSearchField()
    let table = NSTableView()
    private let all = NSFontManager.shared.availableFonts.sorted {
        $0.localizedStandardCompare($1) == .orderedAscending
    }
    private(set) var faces: [String] = []
    var choose: ((String?) -> Void)?
    var cancel: (() -> Void)?

    override func loadView() {
        let root = Panel(frame: NSRect(x: 0, y: 0, width: 316, height: 364))
        view = root
        search.placeholderString = "Search installed fonts"
        search.setAccessibilityLabel("Search installed fonts")
        search.delegate = self
        search.place(12, 12, 292, 28)
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = 33
        table.intercellSpacing = .zero
        table.addTableColumn(NSTableColumn(identifier: .init("Face")))
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(click)
        table.setAccessibilityLabel("Font faces")
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.place(0, 47, 316, 269)
        scroll.documentView = table
        table.sizeLastColumnToFit()
        let reset = ActionButton(
            "arrow.counterclockwise", title: "Use Default Font", tip: "Remove custom font", size: 13)
        reset.place(12, 322, 292, 30)
        reset.run = { [weak self] in self?.choose?(nil) }
        root.add(search, scroll, reset)
        filter("")
    }
    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(search)
    }

    func filter(_ query: String) {
        let words = query.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
        faces =
            words.isEmpty
            ? all : all.filter { face in words.allSatisfy { face.localizedCaseInsensitiveContains(String($0)) } }
        table.reloadData()
        if !faces.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { faces.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("Face")
        let text = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? label()
        text.identifier = id
        let font = NSFont(name: faces[row], size: 16)
        let name = font?.displayName ?? faces[row]
        let title = NSMutableAttributedString(
            string: "Aa   ", attributes: [.font: font ?? NSFont.systemFont(ofSize: 16)])
        title.append(NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
        text.attributedStringValue = title
        text.toolTip = faces[row]
        return text
    }

    @objc private func click() {
        if faces.indices.contains(table.clickedRow) { choose?(faces[table.clickedRow]) }
    }
    func controlTextDidChange(_ obj: Notification) { filter(search.stringValue) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            guard !faces.isEmpty else { return true }
            let step = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            let row = max(0, min(table.selectedRow + step, faces.count - 1))
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        case #selector(NSResponder.insertNewline(_:)):
            if faces.indices.contains(table.selectedRow) { choose?(faces[table.selectedRow]) }
        case #selector(NSResponder.cancelOperation(_:)): cancel?()
        default: return false
        }
        return true
    }
}
