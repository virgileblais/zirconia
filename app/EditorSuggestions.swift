import AppKit

private final class MathHint: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A completion replaces the unfinished target, preserving an existing label,
/// heading fragment, embed marker and closing brackets.
struct LinkDraft {
    let query: String
    let range: NSRange
    private let suffix: String
    private let embed: Bool

    init?(_ source: String, caret: Int) {
        guard caret >= 2, caret <= source.units else { return nil }
        let text = source.ns
        let start = max(0, caret - 1024)
        let opener = text.range(of: "[[", options: .backwards, range: NSRange(location: start, length: caret - start))
        guard opener.location != NSNotFound, opener.location == 0 || text.character(at: opener.location - 1) != 92
        else { return nil }
        let typed = source.slice(NSRange(location: opener.end, length: caret - opener.end))
        guard typed.rangeOfCharacter(from: CharacterSet(charactersIn: "[]#|\n\r")) == nil else { return nil }
        let query = typed.trimmingCharacters(in: CharacterSet(charactersIn: "/")).trimmed
        self.query = query.removingPercentEncoding ?? query
        embed = opener.location > 0 && text.character(at: opener.location - 1) == 33
        let tail = source.slice(NSRange(location: caret, length: min(1024, text.length - caret)))
        let following = tail.prefix { $0 != "\n" && $0 != "\r" && $0 != "[" }
        var end = caret
        if let close = following.range(of: "]]") {
            let rest = following[..<close.lowerBound]
            suffix = String(rest.drop(while: { $0 != "#" && $0 != "|" }))
            end += String(rest).units + 2
        } else {
            suffix = ""
            if following.first == "]" { end += 1 }
        }
        range = NSRange(location: opener.location, length: end - opener.location)
    }

    func link(to entry: Entry) -> String {
        let label = entry.title
        let useAlias =
            !embed && suffix.isEmpty && !label.isEmpty
            && label.rangeOfCharacter(from: CharacterSet(charactersIn: "[]|\n\r")) == nil
        return "[[/\(entry.path.wikiComponent)\(useAlias ? "|" + label : suffix)]]"
    }
}

private final class LinkChoice: HoverPanel {
    let file = FileRow()
    let hint = label("Tab ⇥", 11, .medium, .secondaryLabelColor)
    var accept: (() -> Void)?
    var selected = false {
        didSet {
            hint.isHidden = !selected
            setAccessibilitySelected(selected)
            hoverChanged()
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = 9
        add(file, hint)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        file.place(0, 0, bounds.width - (selected ? 48 : 0), bounds.height)
        hint.place(bounds.width - 45, (bounds.height - 16) / 2, 42, 16)
    }
    override func hoverChanged() {
        fill =
            selected
            ? NSColor.labelColor.withAlphaComponent(0.105) : hovered ? NSColor.labelColor.withAlphaComponent(0.05) : nil
        needsLayout = true
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { accept?() }
    override func accessibilityPerformPress() -> Bool {
        accept?()
        return true
    }
}

/// The note keeps first responder. No panel, external events or edits are
/// needed to display a suggestion.
final class EditorSuggestions {
    private weak var editor: SourceEditor?
    var repository: (() -> Vault?)?
    var icon: ((String) -> FileIcon?)?
    private let request = FileSearch(limit: 6, delay: 0.025)
    private var draft: LinkDraft?
    private var revision = -1
    private var caret = -1
    private var hint: MathHint?
    var answer: String? { hint?.stringValue }
    private var list: Glass?
    private var choices: [LinkChoice] = []
    private(set) var entries: [Entry] = []
    private(set) var index = 0
    var pending: Bool { request.isPending }

    init(_ editor: SourceEditor) {
        self.editor = editor
        request.onChange = { [weak self] in self?.reload() }
        request.onReturn = { [weak self] in self?.acceptPending() }
    }

    private var current: Bool {
        guard let editor, revision == editor.revision, !editor.text.hasMarkedText() else { return false }
        return editor.sourceSelection == NSRange(location: caret, length: 0)
    }

    private func protected(_ editor: SourceEditor, at position: Int) -> Bool {
        editor.model.spans.contains { ($0.kind == "code" || $0.kind == "codeblock") && $0.range.includes(position) }
            || editor.model.blocks.contains { $0.kind != "embed" && $0.range.includes(position) }
    }

    func typed(_ inserted: String) {
        guard let editor, editor.markdown, !editor.large, !editor.text.hasMarkedText(),
            editor.sourceSelection.length == 0
        else {
            dismiss()
            return
        }
        let point = editor.sourceSelection.location
        if inserted.hasSuffix("="), point > 0, editor.source.ns.character(at: point - 1) == 61 {
            dismiss()
            revision = editor.revision
            caret = point
            return
        }
        guard let next = LinkDraft(editor.source, caret: point), let vault = repository?(),
            !protected(editor, at: next.range.location)
        else {
            dismiss()
            return
        }
        if hint != nil { dismiss() }
        revision = editor.revision
        caret = point
        draft = next
        request.search(next.query, vault: vault, scope: .names)
        position()
    }

    func parsed() {
        guard revision >= 0, let editor else { return }
        guard current else {
            dismiss()
            return
        }
        if let draft {
            if protected(editor, at: draft.range.location) {
                dismiss()
                return
            }
        } else if let result = math(in: editor.model) {
            let label = MathHint(labelWithString: result)
            label.font = editor.text.typingAttributes[.font] as? NSFont ?? .systemFont(ofSize: editor.fontSize)
            label.textColor = .secondaryLabelColor
            label.setAccessibilityLabel("Press Tab to insert \(result)")
            hint?.removeFromSuperview()
            hint = label
            editor.addSubview(label, positioned: .above, relativeTo: editor.scroll)
        } else {
            dismiss()
            return
        }
        position()
    }

    private func math(in model: Markdown) -> String? {
        model.spans.first { $0.kind == "mathSuggestion" && $0.end == caret }?.arg
    }

    func selectionChanged() {
        if revision >= 0 && !current { dismiss() }
    }

    func dismiss() {
        revision = -1
        draft = nil
        hint?.removeFromSuperview()
        hint = nil
        request.discard()
        clearList()
    }
    private func clearList() {
        list?.removeFromSuperview()
        list = nil
        choices.removeAll()
        entries.removeAll()
        index = 0
    }

    private func reload() {
        clearList()
        guard let editor, draft != nil, current else { return }
        entries = Array(request.matches.lazy.filter { !$0.directory && $0.path != editor.path }.prefix(5))
        guard !entries.isEmpty else { return }
        let list = Glass(radius: 14)
        self.list = list
        for (i, entry) in entries.enumerated() {
            let row = LinkChoice()
            row.file.display(entry, spec: icon?(entry.path), detail: true)
            row.selected = i == index
            row.setAccessibilityLabel(entry.path)
            row.accept = { [weak self] in self?.accept(i) }
            choices.append(row)
            list.content.addSubview(row)
        }
        editor.addSubview(list, positioned: .above, relativeTo: editor.scroll)
        position()
    }

    private func accept(_ i: Int) {
        guard current, let editor, let draft, entries.indices.contains(i) else {
            dismiss()
            return
        }
        editor.replace(draft.range, with: draft.link(to: entries[i]))
    }
    private func acceptPending() {
        guard current, let editor else {
            dismiss()
            return
        }
        if entries.isEmpty {
            dismiss()
            editor.text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        } else {
            accept(index)
        }
    }

    func handle(_ command: Selector) -> Bool {
        guard current else { return false }
        if command == #selector(NSResponder.cancelOperation(_:)) {
            dismiss()
            return true
        }
        if draft == nil {
            guard command == #selector(NSResponder.insertTab(_:)), let editor else { return false }
            // A very fast Tab can precede the debounced parse. Resolve just
            // this request now, leaving ordinary typing off the main thread.
            let result = answer ?? (try? Markdown.parse(editor.source)).flatMap { math(in: $0) }
            guard let result else {
                dismiss()
                return false
            }
            editor.replace(NSRange(location: caret, length: 0), with: result + "<!--calc-->")
            return true
        }
        if command == #selector(NSResponder.insertTab(_:)), request.isPending {
            request.accept()
            return true
        }
        guard !entries.isEmpty else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            choices[index].selected = false
            let step = command == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            index = (index + step + choices.count) % choices.count
            choices[index].selected = true
            position()
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)):
            accept(index)
        default: return false
        }
        return true
    }

    private func insertionRect(in editor: SourceEditor) -> NSRect? {
        let text = editor.text
        let offset = text.selectedRange().location
        guard offset > 0, offset <= text.string.units, let layout = text.layoutManager,
            let container = text.textContainer
        else { return nil }
        let glyph = layout.glyphIndexForCharacter(at: offset - 1)
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let origin = text.textContainerOrigin
        let caret = NSRect(x: origin.x + rect.maxX, y: origin.y + rect.minY, width: 1, height: rect.height)
        let local = editor.convert(caret, from: text)
        return editor.scroll.frame.intersects(local) ? local : nil
    }

    func position() {
        guard hint != nil || list != nil, let editor else { return }
        guard let caret = insertionRect(in: editor) else {
            list?.isHidden = true
            hint?.isHidden = true
            return
        }
        let viewport = editor.scroll.frame
        if let hint {
            let width = min(viewport.width - 16, ceil(hint.intrinsicContentSize.width) + 5)
            let height = ceil(hint.intrinsicContentSize.height)
            let fits = caret.maxX + width + 10 < viewport.width
            let x = fits ? caret.maxX + 3 : viewport.width - width - 8
            let y = fits ? caret.midY - height / 2 : caret.maxY + 1
            hint.isHidden = false
            hint.place(x, y, width, height)
        }
        guard let list else { return }
        let width = min(358, viewport.width - 16)
        let below = editor.bounds.height - caret.maxY
        let above = caret.minY
        let visible = min(choices.count, max(1, Int((max(below, above) - 21) / 44)))
        let height = CGFloat(visible) * 44 + 10
        let y = below >= height + 7 || below >= above ? caret.maxY + 5 : caret.minY - height - 5
        list.isHidden = width < 100 || height + 5 > max(above, below)
        list.place(min(max(8, caret.maxX - 12), viewport.width - width - 8), y, width, height)
        let first = max(0, index + 1 - visible)
        for (i, row) in choices.enumerated() {
            row.isHidden = i < first || i >= first + visible
            row.place(5, CGFloat(i - first) * 44 + 5, width - 10, 44)
        }
    }
}
