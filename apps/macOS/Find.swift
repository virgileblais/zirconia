import AppKit
import ZirconiaCore
import ZirconiaShared

extension NSTextField {
    func placeCount(_ x: CGFloat, centerY: CGFloat, width: CGFloat) {
        let height = ceil(intrinsicContentSize.height)
        place(x, centerY - height / 2, width, height)
    }
}

final class FindOptions: Panel {
    private let modes = NSPopUpButton()
    private let flags = NSSegmentedControl(labels: ["Aa", "Word"], trackingMode: .selectAny, target: nil, action: nil)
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
        modes.toolTip = "Text, regular expression, or glob with *, ? and [a-z]. Use $1 or $2 for captures."
        flags.controlSize = .small
        flags.setToolTip("Match case", forSegment: 0)
        flags.setToolTip("Whole words only", forSegment: 1)
        flags.setAccessibilityLabel("Match case and whole words")
        flags.target = self
        flags.action = #selector(pickFlag)
        add(modes, flags)
        changed()
    }
    required init?(coder: NSCoder) { fatalError() }
    func query(_ value: String) -> TextQuery {
        TextQuery(pattern: value, mode: mode, caseSensitive: caseSensitive, wholeWord: wholeWord)
    }
    @objc private func pickMode() {
        mode = TextQuery.Mode(rawValue: modes.titleOfSelectedItem?.lowercased() ?? "") ?? .text
    }
    @objc private func pickFlag() {
        if flags.isSelected(forSegment: 0) != caseSensitive { caseSensitive.toggle() }
        if flags.isSelected(forSegment: 1) != wholeWord { wholeWord.toggle() }
    }
    private func changed() {
        flags.setSelected(caseSensitive, forSegment: 0)
        flags.setSelected(wholeWord, forSegment: 1)
        onChange?()
    }
    override func layout() {
        super.layout()
        modes.place(0, 3, 74, 22)
        flags.place(77, 1, bounds.width - 77, 25)
    }
}

extension NSTextField {
    // During a change notification the shared field editor can already
    // contain the next query while the control still holds its old value.
    var liveValue: String { currentEditor()?.string ?? stringValue }
}

func configurePatternField(_ field: NSTextField) {
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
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
    private let group = NSGlassEffectContainerView()
    private let controls = Panel()
    let glass = Glass(radius: 20)
    let replacementGlass = Glass(radius: 18)
    let field = NSSearchField()
    let options = FindOptions()
    let replacement = NSTextField()
    private let expand = ActionButton("chevron.right", tip: "Show replacement (⌥⌘F)", size: 11)
    let count = label("", 12, .regular, .secondaryLabelColor)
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
    var height: CGFloat { (expanded ? 82 : 40) + (error.stringValue.isEmpty ? 0 : 22) }
    var validationMessage: String { error.stringValue }
    var matchCount: Int { current?.count ?? 0 }
    override init(frame: NSRect) {
        super.init(frame: frame)
        group.contentView = controls
        group.pin(to: self)
        controls.add(glass, replacementGlass, replaceOne, replaceAll, error)
        for control in [field, replacement] {
            configurePatternField(control)
            control.drawsBackground = false
            control.isBezeled = false
            control.isBordered = false
            control.delegate = self
        }
        field.placeholderString = options.mode.hint
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.setAccessibilityLabel("Find in file")
        replacement.placeholderString = "Replace with"
        replacement.setAccessibilityLabel("Replace with")
        count.alignment = .center
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        count.setAccessibilityLabel("Match position")
        for button in [replaceOne, replaceAll] {
            button.useBezel(.glass)
            button.isEnabled = false
        }
        options.onChange = { [weak self] in
            guard let self else { return }
            self.field.placeholderString = self.options.mode.hint
            self.replacement.placeholderString = self.options.mode == .text ? "Replace with" : "Replace with, e.g. $1"
            self.refresh()
        }
        glass.content.add(expand, field, options, count, back, next, dismiss)
        replacementGlass.content.addSubview(replacement)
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
        invalidateIntrinsicContentSize()
    }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }
    override func layout() {
        super.layout()
        let w = bounds.width
        glass.place(0, 0, w, 40)
        let counter: CGFloat = w < 600 ? 53 : 92
        let menu = w - 92 - counter - 173
        expand.place(4, 6, 23, 28)
        let fieldHeight = field.intrinsicContentSize.height
        field.place(29, 20 - fieldHeight / 2, menu - 35, fieldHeight)
        options.place(menu, 7, 168, 27)
        count.placeCount(menu + 168, centerY: 20, width: counter)
        back.place(w - 90, 6, 27, 28)
        next.place(w - 62, 6, 27, 28)
        dismiss.place(w - 33, 6, 27, 28)
        for control in [replacementGlass, replaceOne, replaceAll] { control.isHidden = !expanded }
        replacementGlass.place(0, 46, w - 195, 36)
        let inputHeight = replacement.intrinsicContentSize.height
        replacement.place(15, 18 - inputHeight / 2, w - 225, inputHeight)
        replaceOne.place(w - 189, 46, 82, 36)
        replaceAll.place(w - 101, 46, 101, 36)
        error.isHidden = error.stringValue.isEmpty
        error.place(15, expanded ? 86 : 44, w - 30, 18)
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
        let query = options.query(field.liveValue)
        let source = editor.source
        let revision = editor.revision
        let offset = cursor ?? editor.sourceSelection.location
        let value = edit ? replacement.liveValue : nil
        current = nil
        count.toolTip = nil
        count.stringValue = ""
        replaceOne.isEnabled = false
        replaceAll.isEnabled = false
        guard !query.pattern.isEmpty else { return }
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
    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender === field && sender.liveValue.isEmpty { refresh() }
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
