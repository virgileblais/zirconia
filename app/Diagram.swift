import AppKit

/// Preserve the original fence spelling and metadata. Lengthen both fences if
/// an edit introduces a line that might otherwise terminate the block.
enum DiagramFence {
    static func wrap(_ text: String, original: String? = nil) -> String {
        let first = original?.prefix(while: { !$0.isNewline }).description ?? "```mermaid"
        let last = original?.components(separatedBy: "\n").last ?? "```"
        let marker: Character = first.first == "~" ? "~" : "`"
        let opening = first.prefix(while: { $0 == marker })
        let longest = text.split(separator: "\n").reduce(0) { count, line in
            max(count, line.drop(while: { $0.isWhitespace }).prefix(while: { $0 == marker }).count)
        }
        let extra = String(repeating: String(marker), count: max(0, longest + 1 - opening.count))
        return extra + first + "\n" + text + "\n" + (extra.isEmpty ? last : String(opening) + extra)
    }
}

final class DiagramPreview: Panel {
    private let graphic = NSImageView()
    private let status = NSTextField(wrappingLabelWithString: "Rendering diagram…")
    private var ticket: UUID?
    private var task: DispatchWorkItem?
    private var source: String?
    private var dark = false
    private(set) var naturalSize = NSSize(width: 400, height: 116)
    private(set) var failure: String?
    var rendered: Bool { graphic.image != nil }
    var onSize: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        status.alignment = .center
        status.font = .systemFont(ofSize: 12.5)
        status.textColor = .mutedInk
        status.maximumNumberOfLines = 4
        status.lineBreakMode = .byTruncatingTail
        graphic.imageScaling = .scaleProportionallyDown
        graphic.setAccessibilityLabel("Mermaid diagram")
        graphic.pin(to: self)
        addSubview(status)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { cancel() }
    private func cancel() {
        task?.cancel()
        if let ticket { DiagramRenderer.shared.cancel(ticket) }
        ticket = nil
    }
    func discard() {
        cancel()
        graphic.image = nil
        source = nil
    }
    func show(_ body: String, debounce: Bool = false) {
        guard body != source || dark != darkMode else { return }
        cancel()
        source = body
        dark = darkMode
        failure = nil
        status.stringValue = "Rendering diagram…"
        status.textColor = .mutedInk
        status.isHidden = rendered
        let id = UUID()
        ticket = id
        let job = DispatchWorkItem { [weak self] in
            guard let self, self.ticket == id else { return }
            DiagramRenderer.shared.request(id, source: body, dark: self.dark) { [weak self] result in
                guard let self, self.ticket == id else { return }
                self.ticket = nil
                let size = self.naturalSize
                switch result {
                case .success(let image):
                    self.naturalSize = image.size
                    self.graphic.image = image
                    self.status.isHidden = true
                    self.toolTip = nil
                case .failure(let error):
                    self.naturalSize = NSSize(width: 400, height: 116)
                    self.failure = error.localizedDescription
                    self.graphic.image = nil
                    self.status.stringValue = "Couldn’t render diagram\n" + error.localizedDescription
                    self.status.textColor = .systemRed
                    self.status.isHidden = false
                    self.toolTip = error.localizedDescription
                }
                self.needsLayout = true
                if self.naturalSize != size { self.onSize?() }
            }
        }
        task = job
        DispatchQueue.main.asyncAfter(deadline: .now() + (debounce ? 0.22 : 0), execute: job)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let source, darkMode != dark { show(source) }
    }
    override func layout() {
        super.layout()
        status.preferredMaxLayoutWidth = max(60, bounds.width - 28)
        let height = min(bounds.height, ceil(status.intrinsicContentSize.height))
        status.place(14, bounds.midY - height / 2, bounds.width - 28, height)
    }
}

final class DiagramWidget: InlineContent {
    private let source: String
    private let original: String
    private let badge = iconView("flowchart", .mutedInk, 13)
    private let title = label("Mermaid", 12, .medium, .mutedInk)
    private let edit = ActionButton("pencil", title: " Edit", tip: "Edit diagram", size: 12, weight: .medium)
    private let reveal = ActionButton("chevron.left.forwardslash.chevron.right", tip: "Edit Markdown source", size: 12)
    let preview = DiagramPreview()
    init(block: Block, raw: String) {
        source = block.target
        original = raw
        super.init(frame: .zero)
        fill = .page
        stroke = .hairline
        radius = 12
        add(badge, title, edit, reveal, preview)
        edit.run = { [weak self] in self?.openEditor() }
        reveal.run = { [weak self] in self?.onSource?() }
        preview.onSize = { [weak self] in self?.onHeightChange?() }
    }
    required init?(coder: NSCoder) { fatalError() }
    @discardableResult func openEditor() -> DiagramEditor? {
        guard let window else { return nil }
        return DiagramEditor.show(in: window, source: source) { [weak self] updated in
            guard let self, let change = self.onChange, (self.superview as? NoteTextView)?.isEditable == true
            else { return false }
            if updated != self.source { change(DiagramFence.wrap(updated, original: self.original)) }
            return true
        }
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { openEditor() }
    }
    override func updateVisibility(nearby: NSRect, retained: NSRect) {
        if nearby.intersects(frame) { preview.show(source) } else if !retained.intersects(frame) { preview.discard() }
    }
    override func preferredSize(width: CGFloat) -> NSSize {
        let size = preview.naturalSize
        let content = size.height * min(1, (width - 32) / max(1, size.width))
        return NSSize(width: width, height: 58 + min(540, max(88, ceil(content))))
    }
    override func layout() {
        super.layout()
        badge.place(15, 11, 18, 18)
        title.place(38, 11, bounds.width - 140, 18)
        edit.place(bounds.width - 102, 6, 60, 28)
        reveal.place(bounds.width - 39, 6, 28, 28)
        preview.place(16, 39, bounds.width - 32, bounds.height - 58)
    }
}

extension SourceEditor {
    func insertDiagram() {
        guard let window else { return }
        let stamp = revision
        let range = sourceSelection
        let chosen = source.slice(range)
        let input = chosen.isEmpty ? "flowchart LR\n    A[Idea] --> B[Note]" : chosen
        DiagramEditor.show(in: window, source: input) { [weak self] text in
            guard let self, self.revision == stamp, self.text.isEditable else { return false }
            self.insertBlock(DiagramFence.wrap(text), at: range)
            return true
        }
    }
}
