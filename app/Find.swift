import AppKit

struct TextQuery: Equatable {
    enum Mode: String, CaseIterable {
        case text, regex, glob
        var hint: String {
            switch self {
            case .text: return "Find in file"
            case .regex: return "Regex, e.g. (item)-(\\d+)"
            case .glob: return "Glob, e.g. item-??"
            }
        }
    }
    var pattern: String
    var mode: Mode = .text
    var caseSensitive = false
    var wholeWord = false

    var options: [String: Any] {
        ["pattern": pattern, "mode": mode.rawValue, "caseSensitive": caseSensitive, "wholeWord": wholeWord]
    }
    func match(
        in text: String, cursor: Int = 0, index: Int? = nil,
        replacing value: String? = nil, all: Bool = false
    ) throws -> TextMatch {
        var request = options
        request["cursor"] = max(0, cursor)
        request["index"] = index
        request["replacement"] = value
        request["all"] = all
        return try core("find", text, encodeJSON(request))
    }
}

struct TextMatch: Decodable {
    let count, index, start, end: Int
    let replacement: String?
    var range: NSRange { NSRange(location: start, length: end - start) }
    func applying(to text: String) -> String {
        guard count > 0, let replacement else { return text }
        return text.replacing(range, with: replacement)
    }
}

final class FindOptions: Panel {
    private let modes = NSPopUpButton()
    private let matchCase = ActionButton(title: "Aa", tip: "Match case", size: 12, weight: .medium)
    private let word = ActionButton(title: "Word", tip: "Whole words only", size: 11, weight: .medium)
    var onChange: (() -> Void)?
    var mode: TextQuery.Mode = .text {
        didSet {
            modes.selectItem(withTitle: mode.rawValue.capitalized)
            changed()
        }
    }
    var caseSensitive = false { didSet { changed() } }
    var wholeWord = false { didSet { changed() } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        modes.addItems(withTitles: TextQuery.Mode.allCases.map { $0.rawValue.capitalized })
        modes.controlSize = .small
        modes.setAccessibilityLabel("Pattern mode")
        modes.target = self
        modes.action = #selector(pickMode)
        matchCase.run = { [weak self] in self?.caseSensitive.toggle() }
        word.run = { [weak self] in self?.wholeWord.toggle() }
        add(modes, matchCase, word)
        changed()
    }
    required init?(coder: NSCoder) { fatalError() }
    func query(_ value: String) -> TextQuery {
        TextQuery(pattern: value, mode: mode, caseSensitive: caseSensitive, wholeWord: wholeWord)
    }
    @objc private func pickMode() {
        mode = TextQuery.Mode(rawValue: modes.titleOfSelectedItem?.lowercased() ?? "") ?? .text
    }
    private func changed() {
        for (button, value) in [(matchCase, caseSensitive), (word, wholeWord)] {
            button.resting = value ? NSColor.zircon.withAlphaComponent(0.16) : nil
            button.setAccessibilityValue(value ? 1 : 0)
        }
        modes.toolTip = "Text, regular expression, or glob with *, ? and [a-z]. Use $1 or $2 for captures."
        onChange?()
    }
    override func layout() {
        super.layout()
        modes.place(0, 3, 74, 22)
        matchCase.place(77, 1, 29, 25)
        word.place(106, 1, 42, 25)
    }
}

func configurePatternField(_ field: NSTextField) {
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.focusRingType = .none
    field.allowsEditingTextAttributes = false
    field.isAutomaticTextCompletionEnabled = false
}

func preparePatternInput(_ field: NSTextField) {
    guard let input = field.currentEditor() as? NSTextView else { return }
    input.isAutomaticQuoteSubstitutionEnabled = false
    input.isAutomaticDashSubstitutionEnabled = false
    input.isAutomaticTextReplacementEnabled = false
    input.isAutomaticSpellingCorrectionEnabled = false
}

final class FindBar: Panel, NSSearchFieldDelegate {
    let field = NSSearchField()
    let options = FindOptions()
    let replacement = NSTextField()
    private let expand = ActionButton("chevron.right", tip: "Show replacement (⌥⌘F)", size: 11)
    private let count = label("", 11.5, .regular, .mutedInk)
    private let back = ActionButton("chevron.up", tip: "Previous match (⇧⌘G)", size: 12)
    private let next = ActionButton("chevron.down", tip: "Next match (⌘G)", size: 12)
    private let dismiss = ActionButton("xmark", tip: "Close find bar", size: 12)
    private let error = label("", 11.5, .regular, .systemRed)
    let replaceOne = ActionButton(title: "Replace", tip: "Replace and find next", size: 12, weight: .medium)
    let replaceAll = ActionButton(
        title: "Replace All", tip: "Replace all matches in this file", size: 12, weight: .medium)
    weak var editor: SourceEditor?
    var onClose: (() -> Void)?
    private var current: TextMatch?
    private var version = -1
    private let queue = DispatchQueue(label: "Zirconia.find", qos: .userInitiated)
    private var job: DispatchWorkItem?
    private var generation = 0
    private(set) var expanded = false {
        didSet {
            expand.image = symbol(expanded ? "chevron.down" : "chevron.right", 11)
            expand.toolTip = expanded ? "Hide replacement" : "Show replacement (⌥⌘F)"
            expand.setAccessibilityLabel(expand.toolTip)
            invalidateLayout()
        }
    }
    var height: CGFloat { (expanded ? 73 : 39) + (error.stringValue.isEmpty ? 0 : 20) }
    var validationMessage: String { error.stringValue }
    var matchCount: Int { current?.count ?? 0 }
    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = .subtle
        radius = 11
        for control in [field, replacement] {
            configurePatternField(control)
            control.delegate = self
        }
        field.placeholderString = options.mode.hint
        field.setAccessibilityLabel("Find in file")
        replacement.placeholderString = "Replace with"
        replacement.setAccessibilityLabel("Replace with")
        count.alignment = .right
        for button in [replaceOne, replaceAll] {
            button.resting = .page
            button.isEnabled = false
        }
        options.onChange = { [weak self] in
            guard let self else { return }
            self.field.placeholderString = self.options.mode.hint
            self.replacement.placeholderString = self.options.mode == .text ? "Replace with" : "Replace with, e.g. $1"
            self.refresh()
        }
        add(expand, field, options, count, back, next, dismiss, replacement, replaceOne, replaceAll, error)
        expand.run = { [weak self] in self?.expanded.toggle() }
        back.run = { [weak self] in self?.move(-1) }
        next.run = { [weak self] in self?.move(1) }
        dismiss.run = { [weak self] in self?.onClose?() }
        replaceOne.run = { [weak self] in self?.apply(all: false) }
        replaceAll.run = { [weak self] in self?.apply(all: true) }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func invalidateLayout() {
        needsLayout = true
        superview?.needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        let counter: CGFloat = w < 600 ? 53 : 92
        let menu = w - 92 - counter - 155
        expand.place(4, 6, 23, 27)
        field.place(29, 6, menu - 35, 27)
        options.place(menu, 6, 148, 27)
        count.place(menu + 148, 11, counter, 18)
        back.place(w - 90, 5, 27, 28)
        next.place(w - 62, 5, 27, 28)
        dismiss.place(w - 33, 5, 27, 28)
        for control in [replacement, replaceOne, replaceAll] { control.isHidden = !expanded }
        replacement.place(29, 40, w - 221, 26)
        replaceOne.place(w - 184, 39, 77, 27)
        replaceAll.place(w - 100, 39, 91, 27)
        error.isHidden = error.stringValue.isEmpty
        error.place(30, expanded ? 68 : 36, w - 45, 18)
    }
    func start(replace: Bool) {
        expanded = replace
        if let editor, options.mode == .text {
            let r = editor.sourceSelection
            if r.length > 0 && r.length < 120 { field.stringValue = editor.source.slice(r) }
        }
        window?.makeFirstResponder(field)
        field.selectText(nil)
        preparePatternInput(field)
        refresh()
    }
    func cancelPending() {
        job?.cancel()
        job = nil
        generation &+= 1
    }
    private func showError(_ message: String = "") {
        guard error.stringValue != message else { return }
        error.stringValue = message
        error.toolTip = message
        invalidateLayout()
    }
    func refresh(index: Int? = nil, cursor: Int? = nil, edit: Bool = false, all: Bool = false) {
        cancelPending()
        let request = generation
        showError()
        guard let editor else { return }
        let query = options.query(field.stringValue)
        let source = editor.source
        let revision = editor.revision
        let offset = cursor ?? editor.sourceSelection.location
        let value = edit ? replacement.stringValue : nil
        current = nil
        count.toolTip = nil
        replaceOne.isEnabled = false
        replaceAll.isEnabled = false
        guard !query.pattern.isEmpty else {
            count.stringValue = ""
            return
        }
        let work = {
            Result { try query.match(in: source, cursor: offset, index: index, replacing: value, all: all) }
        }
        let finish: (Result<TextMatch, Error>) -> Void = { [weak self, weak editor] result in
            guard let self, let editor, self.generation == request else { return }
            self.job = nil
            guard editor.revision == revision else {
                if edit { editor.onNotice?("The text changed. Review the matches again.") }
                self.refresh()
                return
            }
            do {
                let hit = try result.get()
                self.version = revision
                self.current = hit
                guard hit.count > 0 else {
                    self.count.stringValue = "None"
                    return
                }
                self.count.stringValue = "\(hit.index + 1)/\(hit.count)"
                self.count.toolTip = "\(hit.index + 1) of \(hit.count)"
                self.replaceOne.isEnabled = true
                self.replaceAll.isEnabled = true
                if let substitution = hit.replacement {
                    guard editor.text.isEditable else { return }
                    let changed = !source.slice(hit.range).utf8.elementsEqual(substitution.utf8)
                    if changed { editor.replace(hit.range, with: substitution, reveal: false) }
                    if all { editor.onNotice?(changed ? "Replaced \(hit.count.formatted()) matches" : "No changes") }
                    let advance = hit.range.length == 0 ? 1 : 0
                    self.refresh(cursor: hit.start + substitution.units + advance)
                    return
                }
                editor.focus(hit.range, edit: false, revealSyntax: true)
                if hit.range.length > 0 { editor.text.showFindIndicator(for: editor.text.selectedRange()) }
            } catch {
                self.count.stringValue = ""
                self.showError(error.localizedDescription)
            }
        }
        // Never block the main run loop compiling a user expression or
        // scanning a large source. A stale reply cannot change another note.
        if source.utf8.count <= 32_768 && query.mode == .text && !query.wholeWord && !edit {
            finish(work())
        } else {
            let task = DispatchWorkItem {
                let answer = work()
                DispatchQueue.main.async { finish(answer) }
            }
            job = task
            queue.asyncAfter(deadline: .now() + (edit || index != nil ? 0 : 0.05), execute: task)
        }
    }
    func move(_ direction: Int) {
        guard let editor, editor.revision == version, let current, current.count > 0 else {
            refresh()
            return
        }
        refresh(index: (current.index + direction + current.count) % current.count)
    }
    private func apply(all: Bool) {
        guard let editor, editor.revision == version, let current, current.count > 0 else {
            refresh()
            return
        }
        refresh(index: current.index, edit: true, all: all)
    }
    func controlTextDidBeginEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField { preparePatternInput(field) }
    }
    func controlTextDidChange(_ obj: Notification) {
        // Editing a template does not change the selected match. In
        // particular, Return should work immediately after the last key.
        if obj.object as? NSTextField === replacement, current != nil { return }
        refresh()
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): onClose?()
        case #selector(NSResponder.insertNewline(_:)):
            if control === replacement {
                apply(all: false)
            } else {
                move(NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
            }
        default: return false
        }
        return true
    }
}
