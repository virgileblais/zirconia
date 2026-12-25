import AppKit
import ZirconiaCore
import ZirconiaShared
import ZirconiaStorage

/// A short, selectable sample keeps even a very long single line inexpensive.
/// The original UTF-16 range is also kept for jumping to the match.
private final class Sample: Panel {
    private let content = NSTextView()
    private let scroll = NSScrollView()

    init(_ title: String) {
        super.init(frame: .zero)
        radius = 10
        stroke = .separatorColor
        content.drawsBackground = false
        content.isEditable = false
        content.isSelectable = true
        content.isVerticallyResizable = true
        content.isHorizontallyResizable = false
        content.textContainer?.widthTracksTextView = true
        content.autoresizingMask = [.width]
        content.textContainerInset = NSSize(width: 6, height: 8)
        content.setAccessibilityLabel(title)
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = content
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        scroll.place(2, 2, bounds.width - 4, bounds.height - 4)
        content.setFrameSize(
            NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, content.frame.height)))
    }
    func show(_ left: String, _ value: String, _ right: String, color: NSColor) {
        let marked = value.isEmpty ? "∅" : value
        let range = NSRange(location: left.units, length: marked.units)
        let text = NSMutableAttributedString(
            string: left + marked + right,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor,
            ])
        text.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.25), range: range)
        content.textStorage?.setAttributedString(text)
        content.scrollRangeToVisible(NSRange(location: range.location, length: 0))
    }
}

final class ChangePreview: Panel {
    private let path = label("", 13, .medium, .ink)
    private let previous = ActionButton("chevron.up", tip: "Previous occurrence", size: 12)
    let next = ActionButton("chevron.down", tip: "Next occurrence", size: 12)
    private let number = label("", 12, .regular, .mutedInk)
    private let before = label("Before", 11.5, .medium, .mutedInk)
    private let after = label("After this match", 11.5, .medium, .mutedInk)
    private let original = Sample("Original text")
    private let revised = Sample("Replacement preview")
    let open = ActionButton("arrow.up.forward.square", tip: "Open file at this match", size: 14)
    private let worker = DispatchQueue(label: "Zirconia.preview-match", qos: .userInitiated)
    private var job: DispatchWorkItem?
    private var generation = 0
    private var row: FolderChange?
    private var query: FolderQuery?
    private var occurrence = 0
    private(set) var match: TextMatch?
    var onOpen: ((String, NSRange) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        number.alignment = .center
        number.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        path.lineBreakMode = .byTruncatingMiddle
        add(path, open, previous, next, number, before, original, after, revised)
        previous.run = { [weak self] in self?.move(-1) }
        next.run = { [weak self] in self?.move(1) }
        open.run = { [weak self] in self?.openCurrent() }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func openCurrent() {
        guard let path = row?.path, let match else { return }
        onOpen?(path, match.range)
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        let area = floor((bounds.height - 83) / 2)
        path.place(1, 4, w - 167, 18)
        open.place(w - 163, 0, 27, 26)
        previous.place(w - 133, 0, 25, 26)
        number.placeCount(w - 107, centerY: 13, width: 80)
        next.place(w - 25, 0, 25, 26)
        before.place(2, 33, 180, 17)
        original.place(0, 53, w, area)
        after.place(2, area + 61, 180, 17)
        revised.place(0, area + 83, w, area)
    }

    func select(_ row: FolderChange?, query: FolderQuery?) {
        self.row = row
        self.query = query
        occurrence = 0
        move(0)
    }
    private func move(_ step: Int) {
        generation += 1
        job?.cancel()
        match = nil
        open.isEnabled = false
        original.isHidden = true
        revised.isHidden = true
        guard let row, let query else {
            isHidden = true
            return
        }
        isHidden = false
        path.stringValue = row.path
        path.toolTip = row.path
        previous.isEnabled = row.count > 1
        next.isEnabled = row.count > 1
        occurrence = (occurrence + step + row.count) % row.count
        number.stringValue = "\(occurrence+1) / \(row.count)"
        let id = generation
        let index = occurrence
        let task = DispatchWorkItem { [weak self] in
            guard let hit = try? query.search.match(in: row.original, index: index, replacing: query.replacement),
                hit.count > 0, let value = hit.replacement
            else { return }
            let text = row.original.ns
            let start = hit.start > 190 ? text.rangeOfComposedCharacterSequence(at: hit.start - 190).location : 0
            let end =
                hit.end + 400 < text.length ? text.rangeOfComposedCharacterSequence(at: hit.end + 400).end : text.length
            func clip(_ from: Int, _ to: Int) -> String {
                guard to > from else { return "" }
                return text.substring(with: NSRange(location: from, length: to - from))
            }
            let left = (start > 0 ? "…" : "") + clip(start, hit.start)
            let right = clip(hit.end, end) + (end < text.length ? "…" : "")
            let cut =
                hit.range.length > 1600 ? text.rangeOfComposedCharacterSequence(at: hit.start + 1600).location : hit.end
            let original = clip(hit.start, cut) + (cut < hit.end ? "…" : "")
            let prefix = value.prefix(1600)
            let revised = String(prefix) + (prefix.endIndex == value.endIndex ? "" : "…")
            DispatchQueue.main.async {
                guard let self, self.generation == id else { return }
                self.job = nil
                self.match = hit
                self.open.isEnabled = true
                self.original.isHidden = false
                self.revised.isHidden = false
                self.original.show(left, original, right, color: .systemRed)
                self.revised.show(left, revised, right, color: .systemGreen)
            }
        }
        job = task
        worker.async(execute: task)
    }
}
