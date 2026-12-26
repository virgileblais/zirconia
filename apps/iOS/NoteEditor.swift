import SwiftUI
import UIKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

struct NoteEditor: UIViewRepresentable {
    let space: Workspace
    let tab: NoteTab
    let buffer: NoteBuffer
    let points: Double
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeUIView(context: Context) -> WritingView {
        // Build the TextKit 1 stack explicitly. UITextView's factory initializer
        // can bypass a Swift subclass's stored property initializers.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = WritingView(frame: .zero, textContainer: container)
        view.configure(space: space, tab: tab, buffer: buffer)
        return view
    }
    func updateUIView(_ view: WritingView, context: Context) {
        _ = typeSize
        let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: points)
        view.update(size: scaled, live: tab.live, wide: tab.wide)
    }
    static func dismantleUIView(_ view: WritingView, coordinator: ()) {
        view.detach()
    }
}

final class WritingView: UITextView, UITextViewDelegate, UIGestureRecognizerDelegate, NSTextStorageDelegate {
    private(set) weak var space: Workspace?
    private(set) weak var tab: NoteTab?
    private(set) var buffer: NoteBuffer!
    var invalidAction = InvalidAction()
    private var projection = Projection(source: "", model: Markdown(), live: false, active: nil, folded: [])
    private var style = EditorStyle(size: 17, live: false)
    private var wide = false
    private var rendering = false
    private var renderedWidth: CGFloat = 0
    private var line: NSRange?
    private var editingCode: NSRange?
    private var pending = false
    private var needsFocus = false
    private var singleTap: UITapGestureRecognizer!
    private var action: (() -> Void)?
    private var styledRegion: NSRange?
    private static let clearPixel = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    private var blocks = [Int: InlineHost]()
    private var hasBlocks = false
    private var patches = [TextPatch]()
    private var requested: TextPatch?
    private var revision = -1
    private var pendingScroll = false
    private var usesSource: Bool { buffer.large || !buffer.markdown }

    func configure(space: Workspace, tab: NoteTab, buffer: NoteBuffer) {
        self.space = space
        self.tab = tab
        self.buffer = buffer
        backgroundColor = .page
        tintColor = .azure
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        layoutManager.allowsNonContiguousLayout = usesSource
        keyboardDismissMode = .interactive
        alwaysBounceVertical = true
        smartDashesType = .no
        smartQuotesType = .no
        smartInsertDeleteType = .no
        adjustsFontForContentSizeCategory = true
        accessibilityLabel = "Note"
        accessibilityIdentifier = "editor"
        autocorrectionType = buffer.markdown ? .default : .no
        autocapitalizationType = buffer.markdown ? .sentences : .none
        delegate = self
        textStorage.delegate = self
        textDropDelegate = self
        addInteraction(UIDropInteraction(delegate: self))
        singleTap = UITapGestureRecognizer(target: self, action: #selector(activate))
        singleTap.delegate = self
        addGestureRecognizer(singleTap)
        for existing in gestureRecognizers ?? [] {
            if let other = existing as? UITapGestureRecognizer, other !== singleTap, other.numberOfTapsRequired == 1 {
                other.require(toFail: singleTap)
            }
        }
        pendingScroll = buffer.sourceSelection.location > 0
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // SwiftUI may prepare and discard an extra view when the size class changes.
        // Only an editor that reaches a window can take over the tab's callbacks.
        guard window != nil, let tab, tab.buffer === buffer, delegate === self, tab.editorView !== self else { return }
        tab.editorView = self
        tab.paint = { [weak self] scroll in self?.render(scroll: scroll) }
        tab.focus = { [weak self] edit in
            if edit { self?.becomeFirstResponder() } else { self?.resignFirstResponder() }
        }
        needsFocus = tab.editOnOpen
    }

    func detach() {
        if tab?.editorView === self {
            tab?.editorView = nil
            tab?.paint = nil
            tab?.focus = nil
            tab?.editing = false
        }
        delegate = nil
        textStorage.delegate = nil
        for view in blocks.values { view.removeFromSuperview() }
        blocks.removeAll()
    }

    func update(size: CGFloat, live: Bool, wide: Bool) {
        let newLive = live && !buffer.large
        if size != style.size || newLive != style.live || wide != self.wide || revision == -1 {
            self.wide = wide
            style = EditorStyle(size: size, live: newLive)
            renderedWidth = 0
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40, let buffer, !rendering else { return }
        if renderedWidth != bounds.width {
            renderedWidth = bounds.width
            let padding: CGFloat = bounds.width < 600 ? 22 : 40
            let side = wide ? padding : max(padding, floor((bounds.width - 700) / 2))
            textContainerInset = UIEdgeInsets(top: 17, left: side, bottom: 84, right: side)
            render(scroll: isFirstResponder || pendingScroll)
        }
        if needsFocus && window != nil {
            needsFocus = false
            tab?.editOnOpen = false
            DispatchQueue.main.async { [weak self] in self?.becomeFirstResponder() }
        }
        if buffer.large || !buffer.markdown { colorViewport() }
        placeBlocks()
    }

    private func render(scroll: Bool) {
        guard let buffer, let tab, !rendering else { return }
        guard markedTextRange == nil, bounds.width > 40 else {
            pendingScroll = pendingScroll || scroll
            return
        }
        guard buffer.parsed == buffer.revision else {
            pendingScroll = pendingScroll || scroll
            return
        }
        rendering = true
        defer { rendering = false }
        let selection = buffer.sourceSelection.clamped(to: buffer.source.units)
        let active =
            (isFirstResponder || tab.find.visible) && style.live ? buffer.source.line(at: selection.location) : nil
        line = active
        let document = buffer.model
        projection = Projection(
            source: buffer.source, model: document, live: style.live, active: active, folded: buffer.folded)
        let sourceOnly = usesSource
        // Leave source-only files virtualized. For rendered notes TextKit's
        // estimated heights can move the scroll thumb as new lines appear.
        if layoutManager.allowsNonContiguousLayout != sourceOnly {
            layoutManager.allowsNonContiguousLayout = sourceOnly
        }
        let next =
            sourceOnly
            ? NSMutableAttributedString(string: buffer.source, attributes: style.typing)
            : style.styled(projection: projection, model: document, active: active, markdown: true, ext: tab.path.ext)
        if tab.find.visible, let hit = tab.find.current {
            let highlight = projection.visibleRange(hit.range).clamped(to: next.length)
            next.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.62), range: highlight)
        }
        let width = max(20, bounds.width - textContainerInset.left - textContainerInset.right - 1)
        hasBlocks = false
        for change in projection.changes {
            guard let block = change.block, change.visible.length == 1 else { continue }
            let marker = NSTextAttachment()
            let size = InlineHost.dimensions(
                block, buffer: buffer, width: width, fontSize: style.size, aspect: tab.aspects[block.target])
            marker.image = Self.clearPixel
            marker.bounds = CGRect(origin: .zero, size: size)
            marker.accessibilityLabel = block.label.isEmpty ? block.kind : block.label
            next.addAttribute(.attachment, value: marker, range: change.visible)
            hasBlocks = true
        }
        let previousOffset = contentOffset
        patches.removeAll(keepingCapacity: true)
        requested = nil
        textStorage.setAttributedString(next)
        if !sourceOnly { layoutManager.ensureLayout(for: textContainer) }
        editingCode =
            active == nil
            ? nil
            : document.spans.first {
                $0.kind == "codeblock" && $0.start <= selection.location && selection.location <= $0.end
            }?.range
        selectedRange = projection.visibleRange(selection).clamped(to: textStorage.length)
        if selectedRange.length == 0 { typingAttributes = attributesForInsertion() }
        revision = buffer.revision
        styledRegion = nil
        if previousOffset.y > -adjustedContentInset.top { contentOffset = previousOffset }
        if scroll || pendingScroll {
            pendingScroll = false
            let range = selectedRange
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectedRange == range else { return }
                self.scrollRangeToVisible(NSRange(location: range.location, length: 0))
            }
        }
        setNeedsLayout()
        activityChanged()
    }

    private func attributesForInsertion() -> [NSAttributedString.Key: Any] {
        var attributes = style.typing
        let caret = buffer.sourceSelection.location
        if let editingCode, editingCode.location <= caret && caret <= editingCode.end {
            attributes.merge(style.code) { _, value in value }
        } else if style.live, let line, let level = EditorStyle.headingLevel(in: buffer.source, line: line) {
            attributes.merge(style.heading(level, first: line.location == 0)) { _, value in value }
        }
        return attributes
    }

    private func colorViewport() {
        guard !rendering, markedTextRange == nil, textStorage.length > 0, let path = tab?.path,
            !["txt", "log"].contains(path.ext)
        else { return }
        rendering = true
        defer { rendering = false }
        let glyphs = layoutManager.glyphRange(
            forBoundingRect: bounds.offsetBy(dx: -textContainerInset.left, dy: -textContainerInset.top),
            in: textContainer)
        let visible = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        if let region = styledRegion, region.location <= visible.location && region.end >= visible.end { return }
        let low = max(0, visible.location - 2000)
        let range = NSRange(location: low, length: min(visible.end + 2400, textStorage.length) - low)
        styledRegion = range
        guard range.length > 0 else { return }
        let excerpt = buffer.source.slice(range)
        let styled = NSMutableAttributedString(string: excerpt, attributes: style.typing)
        if buffer.markdown, let model = try? Markdown.parse(excerpt) {
            let raw = Projection(source: excerpt, model: model, live: false, active: nil, folded: [])
            styled.setAttributedString(
                style.styled(projection: raw, model: model, active: nil, markdown: true, ext: path.ext))
        } else {
            CodeInk.color(styled, range: NSRange(location: 0, length: styled.length), language: path.ext)
        }
        textStorage.beginEditing()
        styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length)) { attributes, piece, _ in
            textStorage.setAttributes(attributes, range: NSRange(location: low + piece.location, length: piece.length))
        }
        textStorage.endEditing()
    }

    private func placeBlocks() {
        guard !rendering, let tab, let space else { return }
        guard hasBlocks || !blocks.isEmpty else { return }
        var available = blocks
        var placed = [Int: InlineHost]()
        let viewport = bounds.insetBy(dx: 0, dy: -260).offsetBy(
            dx: -textContainerInset.left, dy: -textContainerInset.top)
        if hasBlocks {
            let glyphs = layoutManager.glyphRange(forBoundingRect: viewport, in: textContainer)
            let shown = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            for change in projection.substitutions(in: shown) {
                let index = change.visible.location
                guard let block = change.block, change.visible.length == 1, index < textStorage.length,
                    let attachment = textStorage.attribute(.attachment, at: index, effectiveRange: nil)
                        as? NSTextAttachment
                else { continue }
                let glyph = layoutManager.glyphIndexForCharacter(at: index)
                let rect = layoutManager.boundingRect(
                    forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
                let frame = CGRect(
                    origin: CGPoint(x: rect.minX + textContainerInset.left, y: rect.minY + textContainerInset.top),
                    size: attachment.bounds.size)
                let view: InlineHost
                if let current = available[index], current.matches(block, buffer: buffer, size: style.size) {
                    view = current
                    available.removeValue(forKey: index)
                } else if block.kind == "embed",
                    let closest = available.filter({
                        $0.value.block.kind == "embed" && $0.value.block.target == block.target
                    }).min(by: { abs($0.key - index) < abs($1.key - index) })
                {
                    view = closest.value
                    available.removeValue(forKey: closest.key)
                    view.rebase(block, tab: tab, space: space, size: style.size)
                } else {
                    view = InlineHost(block, buffer: buffer, tab: tab, space: space, size: style.size)
                    addSubview(view)
                }
                view.frame = frame
                placed[index] = view
            }
        }
        blocks = placed
        for view in available.values { view.removeFromSuperview() }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard let tab, let buffer, markedTextRange == nil, space?.panel == nil else { return nil }
        func key(_ input: String, _ flags: UIKeyModifierFlags = []) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(handleKey))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        var commands = [key("z", .command), key("z", [.command, .shift])]
        if space?.commandTab === tab {
            for shortcut in TabShortcut.allCases {
                let command = key(shortcut.rawValue, shortcut.modifiers)
                command.discoverabilityTitle = shortcut.title
                commands.append(command)
            }
        }
        if buffer.markdown {
            commands += [key("b", .command), key("i", .command), key("u", .command), key("e", .command)]
            commands += [key("\t"), key("\t", .shift)]
        }
        if !tab.suggestions.entries.isEmpty {
            commands += [key(UIKeyCommand.inputUpArrow), key(UIKeyCommand.inputDownArrow), key("\r")]
        }
        if tab.suggestions.visible { commands.append(key(UIKeyCommand.inputEscape)) }
        return commands
    }

    override func toggleBoldface(_ sender: Any?) {
        if buffer?.markdown == true { space?.format(.bold) } else { super.toggleBoldface(sender) }
    }
    override func toggleItalics(_ sender: Any?) {
        if buffer?.markdown == true { space?.format(.italic) } else { super.toggleItalics(sender) }
    }
    override func toggleUnderline(_ sender: Any?) {
        if buffer?.markdown == true { space?.format(.underline) } else { super.toggleUnderline(sender) }
    }

    @objc private func handleKey(_ key: UIKeyCommand) {
        guard let space, let tab, let buffer else { return }
        if let input = key.input, let shortcut = TabShortcut(rawValue: input),
            key.modifierFlags == shortcut.modifiers
        {
            shortcut.perform(in: space, from: tab)
            return
        }
        let shift = key.modifierFlags.contains(.shift)
        switch key.input {
        case "z":
            if shift ? tab.hasRedo : tab.hasUndo { space.undo(redo: shift) } else { invalidAction.signal() }
        case "b": space.format(.bold)
        case "i": space.format(.italic)
        case "u": space.format(.underline)
        case "e": space.format(.code)
        case UIKeyCommand.inputUpArrow: tab.suggestions.move(-1)
        case UIKeyCommand.inputDownArrow: tab.suggestions.move(1)
        case UIKeyCommand.inputEscape: tab.suggestions.clear(buffer)
        case "\r": _ = tab.suggestions.accept(buffer)
        case "\t":
            if !shift && tab.suggestions.accept(buffer) { return }
            if !buffer.indentList(outdent: shift), !shift { insertText("\t") }
        default: break
        }
    }

    override func deleteBackward() {
        if markedTextRange == nil && selectedRange == NSRange(location: 0, length: 0) {
            invalidAction.signal()
            return
        }
        super.deleteBackward()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.count == 1, presses.first?.key?.keyCode == .keyboardDeleteForward,
            markedTextRange == nil, selectedRange.location == textStorage.length
        {
            invalidAction.signal()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override var undoManager: UndoManager? { nil }
    override func paste(_ sender: Any?) {
        let pasteboard = UIPasteboard.general
        if buffer.markdown && pasteboard.hasImages && !pasteboard.hasStrings,
            let image = pasteboard.image, let data = image.pngData()
        {
            tab?.attach([.image(data)])
            return
        }
        if let text = pasteboard.string {
            let selection = projection.editingRange(selectedRange)
            let value = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\0", with: "")
            if !buffer.pasteListItem(value, replacing: selection) { buffer.replace(selection, with: value) }
            return
        }
        super.paste(sender)
    }

    override func copy(_ sender: Any?) {
        guard let buffer, selectedRange.length > 0 else {
            invalidAction.signal()
            return
        }
        let range = copyRange()
        UIPasteboard.general.string = buffer.source.slice(range)
    }
    private func copyRange() -> NSRange {
        let exact = projection.editingRange(selectedRange)
        return style.live ? buffer.commandModel.includingFormatting(exact) : exact
    }
    override func cut(_ sender: Any?) {
        guard selectedRange.length > 0 else {
            invalidAction.signal()
            return
        }
        let range = copyRange()
        copy(sender)
        buffer.replace(range, with: "")
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        guard tab?.finishProperty() != false else {
            textView.resignFirstResponder()
            return
        }
        if let tab, tab.find.visible { tab.find.close(tab) }
        tab?.previewFocus.selected = nil
        tab?.editing = true
        queueLine()
    }
    func textViewDidEndEditing(_ textView: UITextView) {
        tab?.editing = false
        tab?.suggestions.clear()
        queueLine()
        if let tab { Task { await tab.save() } }
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard let buffer, !rendering else { return true }
        requested = nil
        guard !text.utf8.contains(0) else {
            invalidAction.signal()
            return false
        }
        guard markedTextRange == nil else { return true }
        if range == selectedRange {
            if text == "\n" || text == "\t", tab?.suggestions.accept(buffer) == true { return false }
            if text == "\n", buffer.continueLine() { return false }
            if text == "\t", buffer.acceptAnswer() || buffer.indentList(outdent: false) { return false }
            if range.length > 0, buffer.surroundSelection(with: text) { return false }
        }
        requested = TextPatch(range, text)
        return true
    }

    func textStorage(
        _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange, changeInLength delta: Int
    ) {
        guard !rendering, editedMask.contains(.editedCharacters), editedRange.location != NSNotFound else { return }
        let previous = NSRange(location: editedRange.location, length: editedRange.length - delta)
        if previous.length >= 0 && editedRange.end <= textStorage.length {
            patches.append(TextPatch(previous, textStorage.mutableString.substring(with: editedRange)))
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !rendering, let buffer else { return }
        defer { requested = nil }
        if patches.contains(where: { $0.text.utf8.contains(0) }) {
            invalidAction.signal()
            patches.removeAll(keepingCapacity: true)
            buffer.finishParsing()
            render(scroll: false)
            return
        }
        let changes = TextPatch.reconcile(patches, result: textStorage.string, requested: requested, in: &projection)
        patches.removeAll(keepingCapacity: true)
        let selection = projection.rawRange(selectedRange)
        tab?.previewFocus.selected = nil
        // Keep the active fence in source coordinates while the parser runs
        // off the input path, including typing at the end of a code line.
        for edit in changes {
            guard let code = editingCode, edit.range.location >= code.location, edit.range.end <= code.end else {
                editingCode = nil
                break
            }
            editingCode?.length += edit.text.units - edit.range.length
        }
        buffer.type(changes, selection: selection)
        revision = buffer.revision
        styledRegion = nil
        if markedTextRange == nil && selectedRange.length == 0 { typingAttributes = attributesForInsertion() }
        activityChanged()
    }
    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !rendering, buffer != nil, projection.display.units == textStorage.length, patches.isEmpty,
            selectedRange.location != NSNotFound
        else { return }
        buffer.sourceSelection = projection.rawRange(selectedRange).clamped(to: buffer.source.units)
        queueLine()
        activityChanged()
    }

    private func activityChanged() {
        guard let tab else { return }
        tab.activity?()
        if tab.editing && markedTextRange == nil { tab.suggestions.update(tab) }
    }
    override func unmarkText() {
        super.unmarkText()
        queueLine()
    }
    private func queueLine() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let buffer = self.buffer else { return }
            self.pending = false
            if self.style.live && self.markedTextRange == nil {
                let active = self.isFirstResponder ? buffer.source.line(at: buffer.sourceSelection.location) : nil
                if self.line != active {
                    self.render(scroll: self.isFirstResponder)
                } else if self.editingCode != nil && self.selectedRange.length == 0 {
                    self.typingAttributes = self.attributesForInsertion()
                }
            }
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === singleTap else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        action = nil
        guard let buffer, style.live, buffer.parsed == buffer.revision else { return false }
        let point = gestureRecognizer.location(in: self)
        if blocks.values.contains(where: { $0.frame.contains(point) }) { return false }
        let location = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = layoutManager.glyphIndex(for: location, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else { return false }
        let box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard box.insetBy(dx: -7, dy: -6).contains(location) else { return false }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        if let change = projection.at(index) {
            if change.kind == "task" {
                action = { buffer.toggleTask(change.raw) }
            } else if change.kind == "fold" {
                action = { [weak self] in
                    guard let heading = buffer.model.headings.first(where: { $0.body == change.raw.location }) else {
                        return
                    }
                    buffer.folded.remove(heading.start)
                    self?.render(scroll: false)
                }
            }
        } else {
            let raw = projection.rawOffset(index)
            if let link = buffer.model.links.first(where: { $0.range.includes(raw) && !$0.embed }),
                line?.includes(raw) != true
            {
                action = { [weak self] in self?.space?.follow(link.target) }
            }
        }
        return action != nil
    }

    @objc private func activate() {
        action?()
        action = nil
    }
}
