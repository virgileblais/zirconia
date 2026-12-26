import AppKit
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

// Reserve typeset space for a native AppKit child (a live player, grid, etc.).
private final class SpacerCell: NSTextAttachmentCell {
    let fixed: NSSize
    init(_ size: NSSize) {
        fixed = size
        super.init(textCell: "")
    }
    required init(coder: NSCoder) { fatalError() }
    override func cellSize() -> NSSize { fixed }
    override func cellBaselineOffset() -> NSPoint { .zero }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int) {}
}

class InlineContent: HoverPanel {
    var onSource: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onOpen: ((String) -> Void)?
    var onHeightChange: (() -> Void)?
    func preferredSize(width: CGFloat) -> NSSize { NSSize(width: width, height: 80) }
    func jump(_ anchor: NoteAnchor) {}
    func updateVisibility(nearby: NSRect, retained: NSRect) {}
}

final class NoteTextView: NSTextView {
    weak var editor: SourceEditor?
    private var headingTracking: NSTrackingArea?
    private var hoveredHeading: Int?
    private lazy var headingButton: ActionButton = {
        let button = ActionButton(size: 11, color: .secondaryLabelColor)
        button.run = { [weak self] in
            guard let self, let start = self.hoveredHeading else { return }
            let frame = self.headingButton.frame
            self.toggleSection(at: NSPoint(x: frame.midX, y: frame.midY), expected: start)
        }
        addSubview(button)
        return button
    }()
    var playAlertSounds: Bool { ((window?.delegate as? Workspace)?.prefs ?? .standard).playAlertSounds }
    static let attachmentTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .init(UTType.gif.identifier), .init(UTType.webP.identifier), .png,
        .init(UTType.jpeg.identifier), .init(UTType.heic.identifier), .tiff,
    ]
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        guard editor?.markdown == true else { return super.readablePasteboardTypes }
        return Self.attachmentTypes + super.readablePasteboardTypes
    }
    // The native manager would replay a second edit in projected coordinates.
    // All note edits (including text input) use SourceEditor.undo instead.
    override var undoManager: UndoManager? { nil }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        editor?.suggestions.dismiss()
        return true
    }

    // A single reusable control lives in the existing text inset. Hovering
    // does not edit the projection or affect the layout of the page.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard headingTracking == nil else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self, userInfo: nil)
        headingTracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === headingTracking {
            showHeadingControl(at: convert(event.locationInWindow, from: nil))
        } else {
            super.mouseEntered(with: event)
        }
    }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        showHeadingControl(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === headingTracking { hideHeadingControl() } else { super.mouseExited(with: event) }
    }
    func hideHeadingControl() {
        guard hoveredHeading != nil else { return }
        hoveredHeading = nil
        headingButton.isHidden = true
    }
    private func showHeadingControl(at point: NSPoint) {
        guard let editor, let (heading, frame) = editor.headingControl(at: point) else {
            return hideHeadingControl()
        }
        guard hoveredHeading != heading.start || headingButton.frame != frame else { return }
        hoveredHeading = heading.start
        let collapsed = editor.folds.contains(heading.start)
        let label = collapsed ? "Expand section" : "Collapse section"
        headingButton.image = symbol(collapsed ? "chevron.right" : "chevron.down", 11, weight: .semibold)
        headingButton.toolTip = label
        headingButton.setAccessibilityLabel(label + " " + heading.title)
        headingButton.frame = frame
        headingButton.isHidden = false
    }
    @discardableResult private func toggleSection(at point: NSPoint, expected: Int? = nil) -> Bool {
        guard let editor, let (heading, _) = editor.headingControl(at: point),
            expected == nil || expected == heading.start
        else { return false }
        let location = convert(point, to: nil)
        editor.toggle(heading)
        showHeadingControl(at: convert(location, from: nil))
        return true
    }
    override func mouseDown(with event: NSEvent) {
        if toggleSection(at: convert(event.locationInWindow, from: nil)) { return }
        hideHeadingControl()
        if editor?.handleClick(event) == true { return }
        super.mouseDown(with: event)
        editor?.selectionSettled()
    }

    override func copy(_ sender: Any?) {
        if selectedRange().length == 0 && !playAlertSounds { return }
        guard let editor, selectedRange().length > 0 else {
            super.copy(sender)
            return
        }
        editor.transferSelection(to: .general, cut: false)
    }
    override func cut(_ sender: Any?) {
        if selectedRange().length == 0 && !playAlertSounds { return }
        guard let editor, selectedRange().length > 0 else {
            super.cut(sender)
            return
        }
        editor.transferSelection(to: .general, cut: true)
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let selected = selectedRange()
        if selected.length > 0, !hasMarkedText(),
            replacementRange.location == NSNotFound || replacementRange == selected,
            let token = (string as? String) ?? (string as? NSAttributedString)?.string,
            editor?.surroundSelection(with: token) == true
        {
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }
    private func attachments(from board: NSPasteboard) -> [IncomingAttachment] {
        guard editor?.markdown == true, let type = board.availableType(from: Self.attachmentTypes) else { return [] }
        if type == .fileURL {
            let urls =
                board.readObjects(
                    forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            return urls.map(IncomingAttachment.file)
        }
        guard let data = board.data(forType: type) else { return [] }
        return [.image(data)]
    }
    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if editor?.markdown == true && Self.attachmentTypes.contains(type) {
            let items = attachments(from: board)
            guard !items.isEmpty, let handle = editor?.onAttachments else { return false }
            handle(items)
            return true
        }
        return super.readSelection(from: board, type: type)
    }
    override func paste(_ sender: Any?) {
        if editor?.markdown == true, let type = NSPasteboard.general.availableType(from: Self.attachmentTypes),
            readSelection(from: .general, type: type)
        {
            return
        }
        pasteAsPlainText(sender)
    }
    override func pasteAsPlainText(_ sender: Any?) {
        if !pasteText(from: .general) { super.pasteAsPlainText(sender) }
    }
    func pasteText(from board: NSPasteboard) -> Bool {
        guard let string = board.string(forType: .string) else { return false }
        let text = string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\0", with: "")
        if isEditable, let editor, editor.pasteListItem(text, replacing: editor.sourceSelection) { return true }
        super.insertText(text, replacementRange: selectedRange())
        return true
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if editor?.markdown == true && sender.draggingPasteboard.availableType(from: Self.attachmentTypes) != nil {
            return .copy
        }
        return super.draggingEntered(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let items = attachments(from: sender.draggingPasteboard)
        if !items.isEmpty, let handle = editor?.onAttachments {
            let location = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
            setSelectedRange(NSRange(location: location, length: 0))
            handle(items)
            return true
        }
        return super.performDragOperation(sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let editor, editor.markdown else { return menu }
        menu.separator()
        menu.entry("Copy Link to Selection", "link") { [weak editor] in editor?.copyAnchor() }
        menu.entry("Copy Block Link", "text.quote") { [weak editor] in editor?.copyBlockLink() }
        menu.entry("Follow Link", "arrow.up.right") { [weak editor] in editor?.followCurrentLink() }
        menu.entry("Fold or Unfold Section", "chevron.right") { [weak editor] in editor?.foldCurrent() }
        return menu
    }
}

final class SourceEditor: Panel, NSTextViewDelegate, MarkdownEditing {
    var commandModel: Markdown { parsed == revision ? model : (try? Markdown.parse(source)) ?? Markdown() }
    var wrappingSelection: NSRange { projection.rawRange(text.selectedRange()).clamped(to: source.units) }

    private let storage = NSTextStorage()
    let scroll = NSScrollView()
    let text: NoteTextView
    let undo = UndoManager()
    private final class TextPatch {
        var range: NSRange
        weak var previous: TextPatch?
        var calculations: [(range: NSRange, previous: String)] = []
        var lastEdit = ProcessInfo.processInfo.systemUptime
        init(_ range: NSRange) { self.range = range }
    }
    private var typingPatch: TextPatch?
    private var latestPatch: TextPatch?
    // A folder can be created between two text edits without changing notes.
    // Keep an undo boundary there, even for consecutive typed characters.
    private(set) var undoDepth = 0
    func endTypingGroup() { typingPatch = nil }
    private var pendingCalculation = false
    private var attachmentPositions = [UUID: NSRange]()
    private(set) var source = ""
    private(set) var positions = LineIndex()
    private(set) var path = ""
    private(set) var markdown = false
    private(set) var live = true {
        didSet { if markdown { onModeChanged?(live) } }
    }
    private var requestedLive = true
    private var hasCalculations = false
    private(set) var frontmatter: FrontmatterPanel?
    private(set) var model = Markdown() {
        didSet {
            hasCalculations = model.spans.contains { $0.kind == "mathResult" }
            updateFrontmatter()
        }
    }
    private(set) var projection = Projection(source: "", model: Markdown(), live: false, active: nil, folded: [])
    private(set) var folds = Set<Int>()
    private(set) var large = false {
        didSet {
            // Estimated line heights make the document grow during momentum
            // scrolling. Reserve lazy layout for oversized source-only files.
            if large != oldValue { text.layoutManager?.allowsNonContiguousLayout = large }
        }
    }
    var fontSize: CGFloat = 16.5
    var fullWidth = false { didSet { if oldValue != fullWidth { needsLayout = true } } }
    var sourceSelection: NSRange {
        let range = text.selectedRange().clamped(to: projection.display.units)
        return projection.editingRange(range).clamped(to: source.units)
    }
    var onChanged: ((String) -> Void)?
    var onModeChanged: ((Bool) -> Void)?
    var onOpen: ((String) -> Void)?
    var onSearch: ((String) -> Void)?
    var onAttachments: (([IncomingAttachment]) -> Void)?
    lazy var suggestions = EditorSuggestions(self)
    var onNotice: ((String) -> Void)?
    var makeBlock: ((Block, String) -> InlineContent?)?

    private var editingLine: NSRange?
    private var continuedHeading: (line: Int, level: Int)?
    private var editingCode: NSRange?
    private var updating = false
    private(set) var revision = 0
    private var parsed = 0
    private var lastWidth: CGFloat = 0
    private var lastMediaHeight: CGFloat = 0
    private var pendingChange: (NSRange, String)?
    private var scheduled: DispatchWorkItem?
    private var repaint: DispatchWorkItem?
    private var activeBlocks = [Int: InlineContent]()
    private var embeds = [InlineContent]()
    private var lastBlockSource = [Int: String]()
    private var selectionTick = 0
    private var viewportHeight: CGFloat { max(1, scroll.contentSize.height) }
    private var parseQueue = DispatchQueue(label: "Zirconia.parse", qos: .userInitiated)
    private var observer: NSObjectProtocol?
    private var visibleStyled: NSRange?
    private var localTyping = false

    override init(frame frameRect: NSRect) {
        // Explicit TextKit 1 stack gives us stable glyph geometry for native embeds.
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.allowsNonContiguousLayout = false
        layout.usesFontLeading = true
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        text = NoteTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), textContainer: container)
        super.init(frame: frameRect)
        text.editor = self
        text.delegate = self
        text.isRichText = false
        text.importsGraphics = false
        text.isEditable = true
        text.isSelectable = true
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = NSSize(width: 0, height: 1)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.allowsUndo = false
        text.usesFindBar = false
        text.usesAdaptiveColorMappingForDarkAppearance = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.insertionPointColor = .zircon
        text.selectedTextAttributes = [.backgroundColor: NSColor.zircon.withAlphaComponent(0.21)]
        text.registerForDraggedTypes(NoteTextView.attachmentTypes + [.string])
        text.setAccessibilityLabel("Note editor")
        // Event-level coalescing can combine an unrelated replacement with
        // preceding input. Give each command a group and join only actual
        // consecutive typing at the same insertion point.
        undo.groupsByEvent = false
        undo.levelsOfUndo = 500
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        // The page is constrained below the title, tabs and Find accessory.
        // An inset alone leaves TextKit free to draw behind the tab strip.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets()
        scroll.contentView.clipsToBounds = true
        scroll.documentView = text
        scroll.pin(to: self)
        scroll.contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView, queue: .main
        ) { [weak self] _ in
            self?.text.hideHeadingControl()
            self?.styleVisible()
            self?.updateEmbeds()
            self?.suggestions.position()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func load(_ content: String, path: String, live requested: Bool, prepared: PreparedSource? = nil) {
        suggestions.dismiss()
        updating = true
        scheduled?.cancel()
        repaint?.cancel()
        for block in activeBlocks.values { block.removeFromSuperview() }
        activeBlocks.removeAll()
        embeds.removeAll()
        lastBlockSource.removeAll()
        if self.path != path {
            frontmatter?.removeFromSuperview()
            frontmatter = nil
        }
        self.path = path
        markdown = FileKind(path) == .markdown
        source = content
        let input = prepared ?? PreparedSource(content, markdown: markdown)
        positions = input.lines
        large = input.large
        requestedLive = requested && markdown
        live = requestedLive && !large
        revision += 1
        editingLine = nil
        folds.removeAll()
        typingPatch = nil
        latestPatch = nil
        undoDepth = 0
        pendingCalculation = false
        undo.removeAllActions()
        attachmentPositions.removeAll()
        pendingChange = nil
        visibleStyled = nil
        model = input.model
        localTyping = false
        parsed = revision
        var start = NSRange(location: 0, length: 0)
        recalculate(&start)
        lastWidth = 0
        setInsets()
        updating = false
        redraw(selection: start, keepScroll: false)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, !updating else { return }
        let changed = setInsets()
        if changed, !large, let container = text.textContainer {
            text.layoutManager?.ensureLayout(for: container)
        }
        let resizedMedia = abs(lastMediaHeight - viewportHeight) > 1 && embeds.contains { $0 is EmbedWidget }
        if (changed && !activeBlocks.isEmpty) || resizedMedia {
            repaint?.cancel()
            let job = DispatchWorkItem { [weak self] in self?.redraw() }
            repaint = job
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: job)
        }
        let height = viewportHeight
        if text.minSize.height != height { text.minSize.height = height }
        suggestions.position()
    }

    private func updateFrontmatter() {
        guard live, !model.fields.isEmpty, let block = model.blocks.first, block.kind == "meta", block.start == 0
        else {
            if let frontmatter {
                frontmatter.removeFromSuperview()
                self.frontmatter = nil
                needsLayout = true
            }
            return
        }
        let header = source.slice(block.range)
        // Body edits reparse the note. Keep the card's scroll and text selection
        // intact when the front matter itself has not changed.
        guard frontmatter?.header != header else { return }
        let top = frontmatter?.values.visibleRect.minY ?? 0
        frontmatter?.removeFromSuperview()
        let card = FrontmatterPanel(header: header, fields: model.fields)
        card.pendingTop = top
        card.onNotice = { [weak self] message in self?.onNotice?(message) }
        card.onEdit = { [weak self, weak card] patch in
            guard let self, let card, self.frontmatter === card,
                self.source.utf8.starts(with: card.header.utf8)
            else { return }
            var selection = self.sourceSelection
            if selection.location >= patch.range.end {
                selection.location += patch.text.units - patch.range.length
            }
            self.replace(patch.range, with: patch.text, select: selection, reveal: false)
        }
        frontmatter = card
        addSubview(card)
        needsLayout = true
    }

    @discardableResult private func setInsets() -> Bool {
        let width = frontmatter?.position(in: bounds.size) ?? bounds.width
        scroll.place(0, 0, width, bounds.height)
        let w = max(100, scroll.contentSize.width)
        let horizontal = fullWidth ? 22 : max(w < 560 ? 22 : 42, (w - (live ? 760 : 980)) / 2)
        let next = max(60, w - 2 * horizontal)
        let inset = NSSize(width: floor(horizontal), height: live ? 23 : 19)
        if text.textContainerInset != inset {
            text.hideHeadingControl()
            text.textContainerInset = inset
        }
        let changed = abs(lastWidth - next) > 1
        lastWidth = next
        return changed
    }

    private var style: EditorStyle { EditorStyle(size: fontSize, live: live) }

    func setLive(_ value: Bool) {
        guard markdown, frontmatter?.finishEditing() != false else { return }
        suggestions.dismiss()
        if large && value {
            onNotice?("Live view is paused above 1 MiB. You can still edit the Markdown source.")
            return
        }
        let selection = sourceSelection
        syncModel()
        requestedLive = value
        live = value
        updateFrontmatter()
        // A Raw selection inside the header must not reveal a second copy
        // of the YAML alongside the Properties panel when returning to Live.
        let selectedBody = selection.length > 0 && selection.location >= (frontmatter?.header.units ?? 0)
        editingLine = live && selectedBody ? source.ns.lineRange(for: selection) : nil
        folds.removeAll()
        setInsets()
        redraw(selection: selection)
        text.scrollRangeToVisible(text.selectedRange())
    }

    // A paste or regex replacement can take a small note past the limit
    // in a single edit. Keep undo in source coordinates across that change.
    @discardableResult private func reconsiderSize() -> Bool {
        let oversized = source.utf8.count > PreparedSource.liveLimit
        guard oversized != large, !text.hasMarkedText() else { return false }
        large = oversized
        live = requestedLive && !large
        scheduled?.cancel()
        localTyping = false
        visibleStyled = nil
        folds.removeAll()
        model = Markdown()
        setInsets()
        return true
    }

    // Changing the active line rarely affects the rest of a note. Repaint
    // only those paragraphs, keeping the rest of TextKit’s layout cache.
    // Fall back to a full render if a structural edit changed any other text.
    private func repaintLines(_ lines: [NSRange], selection: NSRange) -> Bool {
        guard !large, live, !updating, folds.isEmpty, !text.hasMarkedText(),
            model.blocks.allSatisfy({ $0.kind == "meta" }), activeBlocks.isEmpty,
            !lines.isEmpty, lines.allSatisfy({ $0.end <= source.units })
        else { return false }
        let next = Projection(source: source, model: model, live: true, active: editingLine, folded: [])
        let unique = Set(lines).sorted { $0.location > $1.location }
        var patches = [(NSRange, NSAttributedString)]()
        let check = NSMutableString(string: projection.display)
        var boundary = source.units
        for line in unique {
            guard line.end <= boundary else { return false }
            boundary = line.location
            let before = projection.visibleRange(line)
            let after = style.styled(
                projection: next, model: model, active: editingLine, markdown: true, ext: path.ext, fragment: line)
            guard before.end <= check.length else { return false }
            check.replaceCharacters(in: before, with: after.string)
            patches.append((before, after))
        }
        guard check.isEqual(to: next.display), storage.length == projection.display.units else { return false }
        updating = true
        defer { updating = false }
        projection = next
        storage.beginEditing()
        for (range, content) in patches { storage.replaceCharacters(in: range, with: content) }
        storage.endEditing()
        text.setSelectedRange(next.visibleRange(selection).clamped(to: storage.length))
        setTypingStyle(at: selection.location)
        return true
    }

    private func redraw(selection: NSRange? = nil, keepScroll: Bool = true) {
        guard !updating, parsed == revision || large, !text.hasMarkedText(), let storage = text.textStorage else {
            return
        }
        text.hideHeadingControl()
        let raw = (selection ?? sourceSelection).clamped(to: source.units)
        let oldOrigin = scroll.contentView.bounds.origin
        updating = true
        defer { updating = false }
        let timing = PerformanceTrace()
        let previous = activeBlocks
        // Reuse live controls by source, in order, even when editing above
        // them shifted every offset. A linear pass handles duplicate embeds.
        var reusable = [String: [InlineContent]]()
        for key in previous.keys.sorted(by: >) {
            if let source = lastBlockSource[key], let view = previous[key] {
                reusable[source, default: []].append(view)
            }
        }
        var tableIndex = [Int: Int]()
        for block in model.blocks where block.kind == "table" { tableIndex[block.start] = tableIndex.count + 1 }
        projection = Projection(source: source, model: model, live: live, active: editingLine, folded: folds)
        timing.mark("Build projection")
        let attributed =
            large
            ? NSMutableAttributedString(string: source, attributes: style.typing)
            : style.styled(projection: projection, model: model, active: editingLine, markdown: markdown, ext: path.ext)
        timing.mark("Style note")
        activeBlocks.removeAll()
        embeds.removeAll()
        lastBlockSource.removeAll()
        var retained = Set<ObjectIdentifier>()
        var placements = [(Int, InlineContent, NSSize)]()
        lastMediaHeight = viewportHeight
        for c in projection.changes where c.visible.length == 1 {
            guard let b = c.block, b.kind != "meta" else { continue }
            let content = source.slice(c.raw)
            let reused = reusable[content]?.popLast()
            guard let widget = reused ?? makeBlock?(b, content) else { continue }
            retained.insert(ObjectIdentifier(widget))
            if let table = widget as? TableWidget {
                table.tableLink = "/\(path.wikiComponent)#table=\(tableIndex[b.start] ?? 1)"
                table.onExit = { [weak self, weak table] in
                    guard let self, let table, let range = self.rangeFor(table) else { return }
                    let after = min(range.end + 1, self.source.units)
                    self.focus(NSRange(location: after, length: 0), edit: false)
                    self.window?.makeFirstResponder(self.text)
                }
            }
            if widget is EmbedWidget || widget is DiagramWidget { embeds.append(widget) }
            widget.onChange = { [weak self, weak widget] replacement in
                guard let self, let widget, let raw = self.rangeFor(widget) else { return }
                // The grid already holds the recalculated sheet. Keep the
                // same first responder, scroll position and column widths.
                if let table = widget as? TableWidget, table.sheet.source == replacement,
                    let key = self.activeBlocks.first(where: { $0.value === table })?.key
                {
                    self.lastBlockSource[key] = replacement
                }
                self.replace(
                    raw, with: replacement, select: NSRange(location: raw.location + replacement.units, length: 0),
                    reveal: false)
            }
            widget.onSource = { [weak self, weak widget] in
                guard let self, let widget, let raw = self.rangeFor(widget) else { return }
                let start = widget is DiagramWidget ? self.source.line(at: raw.location).end : raw.location
                self.focus(NSRange(location: min(start, raw.end), length: 0))
            }
            widget.onOpen = onOpen
            widget.onHeightChange = { [weak self] in self?.redraw() }
            (widget as? EmbedWidget)?.maximumMediaHeight = max(72, lastMediaHeight - 46)
            let size = widget.preferredSize(width: max(80, lastWidth - 3))
            let spacer = NSTextAttachment(data: nil, ofType: nil)
            spacer.bounds = NSRect(origin: .zero, size: size)
            spacer.attachmentCell = SpacerCell(size)
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 0
            p.paragraphSpacing = 1
            attributed.setAttributes(
                [.attachment: spacer, .paragraphStyle: p, .font: NSFont.systemFont(ofSize: 1)], range: c.visible)
            activeBlocks[b.start] = widget
            lastBlockSource[b.start] = content
            placements.append((c.visible.location, widget, size))
        }
        for widget in previous.values where !retained.contains(ObjectIdentifier(widget)) {
            widget.removeFromSuperview()
        }
        storage.setAttributedString(attributed)
        timing.mark("TextKit storage update")
        let shown = projection.visibleRange(raw).clamped(to: attributed.length)
        text.setSelectedRange(shown)
        setTypingStyle(at: raw.location)
        // Establish the full scroll range before the first scroll event.
        if !large, let manager = text.layoutManager, let container = text.textContainer {
            manager.ensureLayout(for: container)
            timing.mark("Layout text")
            if !placements.isEmpty {
                let height = ceil(manager.usedRect(for: container).maxY + 2 * text.textContainerInset.height + 44)
                text.setFrameSize(
                    NSSize(width: max(1, scroll.contentSize.width), height: max(height, viewportHeight)))
            }
            for (i, widget, size) in placements {
                let glyph = manager.glyphIndexForCharacter(at: i)
                let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                let origin = text.textContainerOrigin
                widget.place(origin.x + rect.minX, origin.y + rect.minY, size.width, size.height)
                if widget.superview !== text { text.addSubview(widget) }
            }
        }
        timing.mark("Place AppKit blocks")
        if keepScroll {
            // Constrain the old position to the newly laid out page.
            let clip = scroll.contentView
            let target = NSRect(origin: oldOrigin, size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        if !embeds.isEmpty { DispatchQueue.main.async { [weak self] in self?.updateEmbeds() } }
        if large {
            visibleStyled = nil
            DispatchQueue.main.async { [weak self] in self?.styleVisible() }
        }
    }

    var currentHeading: String? {
        parsed == revision && !large ? model.title : Markdown.firstTitle(source)
    }
    func retargetNote(_ next: String) {
        path = next
        var index = 0
        for block in model.blocks where block.kind == "table" {
            index += 1
            (activeBlocks[block.start] as? TableWidget)?.tableLink = "/\(path.wikiComponent)#table=\(index)"
        }
    }
    func refreshMissingEmbeds() {
        for case let embed as EmbedWidget in embeds { embed.retryMissing() }
        updateEmbeds()
    }
    private func updateEmbeds() {
        guard !updating, !embeds.isEmpty else { return }
        let rect = scroll.documentVisibleRect
        let nearby = rect.insetBy(dx: 0, dy: -rect.height)
        let retained = rect.insetBy(dx: 0, dy: -rect.height * 4)
        for widget in embeds { widget.updateVisibility(nearby: nearby, retained: retained) }
    }

    private func rangeFor(_ widget: InlineContent) -> NSRange? {
        guard let key = activeBlocks.first(where: { $0.value === widget })?.key else { return nil }
        return projection.changes.first { $0.block?.start == key }?.raw
    }
    func blockView(at offset: Int) -> InlineContent? { activeBlocks[offset] }

    private func styleVisible() {
        guard large, !updating, let storage = text.textStorage, let layout = text.layoutManager,
            let tc = text.textContainer, storage.length > 0
        else { return }
        let glyphs = layout.glyphRange(forBoundingRect: scroll.documentVisibleRect, in: tc)
        let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        if let previous = visibleStyled, NSIntersectionRange(previous, range).length == range.length { return }
        let from = max(0, range.location - 2048)
        let region = NSRange(location: from, length: min(65536, range.end - from + 4096)).clamped(to: storage.length)
        visibleStyled = region
        updating = true
        storage.beginEditing()
        storage.setAttributes(style.typing, range: region)
        CodeInk.color(storage, range: region, language: path.ext)
        storage.endEditing()
        updating = false
    }

    // MARK: Text input and source-level undo

    private func setTypingStyle(at caret: Int) {
        continuedHeading = nil
        var attributes = style.typing
        editingCode =
            live
            ? model.spans.first { $0.kind == "codeblock" && $0.start <= caret && caret <= $0.end }?.range
            : nil
        if editingCode != nil {
            attributes.merge(style.code) { _, new in new }
        } else if live,
            let heading = model.headings.first(where: {
                $0.start <= caret && (caret < $0.body || (caret == $0.body && editingLine?.location == $0.start))
            })
        {
            let line = source.line(at: caret)
            if EditorStyle.headingLevel(in: source, line: line) == nil {
                // Setext headings get their level from a different line.
                // Retain it locally until the parser sees the new text.
                continuedHeading = (line.location, heading.level)
            }
            attributes.merge(style.heading(heading.level, first: projection.visibleOffset(heading.start) == 0)) {
                _, new in new
            }
        }
        text.typingAttributes = attributes
    }

    // The full parse runs off the input path. Give TextKit the same metrics
    // for a newly typed marker or separator before it can draw the first frame.
    private func updateTypingLayout(_ inserted: NSRange) {
        guard live, let line = editingLine, !text.hasMarkedText() else { return }
        updating = true
        defer { updating = false }
        var visible = projection.visibleRange(line).clamped(to: storage.length)
        let body = style.typing
        var next = body
        // A full parse arrives after the key event. Keep the inserted glyphs
        // and their line breaks in the same font throughout that interval.
        if let editingCode, editingCode.includes(line.location) {
            next.merge(style.code) { _, new in new }
            storage.addAttributes(style.code, range: inserted.clamped(to: storage.length))
            text.typingAttributes = next
            return
        }
        storage.beginEditing()
        // A newline typed at the end of a heading can inherit its font.
        // Normalize just the line breaks bordering this edit, including the
        // one left behind when a paragraph is erased.
        let string = storage.mutableString
        if visible.location > 0, inserted.includes(visible.location - 1),
            string.character(at: visible.location - 1) == 10
        {
            storage.setAttributes(body, range: NSRange(location: visible.location - 1, length: 1))
        }
        if visible.length > 0 && string.character(at: visible.end - 1) == 10 {
            visible.length -= 1
            if visible.length == 0 || inserted.includes(visible.end) {
                storage.setAttributes(body, range: NSRange(location: visible.end, length: 1))
            }
        }
        let inherited = continuedHeading?.line == line.location ? continuedHeading?.level : nil
        if let level = EditorStyle.headingLevel(in: source, line: line) ?? inherited,
            !model.spans.contains(where: { $0.kind == "codeblock" && $0.range.includes(line.location) })
        {
            let attributes = style.heading(level, first: visible.location == 0)
            next.merge(attributes) { _, new in new }
            // A new marker can change the level of the whole paragraph.
            let changed = inserted.location <= visible.location + 9 ? visible : NSIntersectionRange(visible, inserted)
            if changed.length > 0 { storage.addAttributes(attributes, range: changed) }
        } else if visible.length > 0 && storage.attribute(.kern, at: visible.location, effectiveRange: nil) != nil {
            storage.removeAttribute(.kern, range: visible)
            storage.addAttributes(next, range: visible)
        }
        storage.endEditing()
        text.typingAttributes = next
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?)
        -> Bool
    {
        if updating { return false }
        guard let replacementString else { return true }
        guard !replacementString.utf8.contains(0) else {
            if text.playAlertSounds { NSSound.beep() }
            return false
        }
        pendingChange = (affectedCharRange, replacementString)
        return true
    }

    private func actualChange() -> (NSRange, String) {
        let old = projection.display.ns
        let new = text.string.ns
        if let (shown, inserted) = pendingChange, shown.end <= old.length,
            old.length - shown.length + inserted.units == new.length
        {
            return (shown, inserted)
        }
        // IMEs and services can make several replacements in one callback.
        var a = 0
        var z = 0
        while a < min(old.length, new.length) && old.character(at: a) == new.character(at: a) { a += 1 }
        if a > 0 && a < old.length && (0xDC00...0xDFFF).contains(old.character(at: a)) { a -= 1 }
        while z < min(old.length, new.length) - a
            && old.character(at: old.length - z - 1) == new.character(at: new.length - z - 1)
        { z += 1 }
        if z > 0 && (0xDC00...0xDFFF).contains(old.character(at: old.length - z)) { z -= 1 }
        return (
            NSRange(location: a, length: old.length - a - z),
            new.substring(with: NSRange(location: a, length: new.length - a - z))
        )
    }

    func textDidChange(_ notification: Notification) {
        guard !updating else { return }
        text.hideHeadingControl()
        let (shown, inserted) = actualChange()
        pendingChange = nil
        let raw = projection.editingRange(shown).clamped(to: source.units)
        localTyping =
            (revision == parsed || localTyping) && live && editingLine == source.line(at: raw.location)
            && !inserted.contains("\n") && !source.slice(raw).contains("\n")
        registerEdit(raw, text: inserted, typing: true)
        shiftSourceMarkers(raw, by: inserted.units - raw.length)
        positions.replace(raw, with: inserted)
        source = source.replacing(raw, with: inserted)
        if projection.changes.isEmpty {
            projection = Projection(source: source, model: model, live: false, active: nil, folded: [])
        } else {
            projection.apply(raw: raw, shown: shown, text: inserted)
        }
        revision += 1
        let selection = sourceSelection
        let caret = selection.location
        pendingCalculation = pendingCalculation || hasCalculations || inserted.contains("<!--calc-->")
        let sizeChanged = reconsiderSize()
        editingLine = live ? source.line(at: caret) : nil
        if sizeChanged && large {
            syncModel()
            redraw(selection: selection)
        } else {
            updateTypingLayout(NSRange(location: shown.location, length: inserted.units))
        }
        onChanged?(source)
        scheduleParse()
        suggestions.typed(inserted)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !updating, pendingChange == nil else { return }
        suggestions.selectionChanged()
        selectionTick += 1
        let tick = selectionTick
        DispatchQueue.main.async { [weak self] in
            guard let self, tick == self.selectionTick else { return }
            self.selectionSettled()
        }
    }

    func selectionSettled() {
        guard live && !updating && pendingChange == nil && !text.hasMarkedText(),
            window?.firstResponder === text
        else { return }
        let selection = sourceSelection
        // Never collapse the line being selected. Hiding the delimiters here
        // turns a selection such as "###" into a zero-length insertion point.
        guard selection.length == 0 else { return }
        let line = source.line(at: selection.location)
        guard line != editingLine else { return }
        // Avoid replacing the backing store while the user is dragging text.
        if NSEvent.pressedMouseButtons != 0 { return }
        let previous = editingLine
        editingLine = line
        if parsed == revision {
            if !repaintLines([previous, line].compactMap { $0 }, selection: selection) { redraw(selection: selection) }
        } else {
            localTyping = false
        }
    }

    private func syncModel() {
        // Moving the caret or folding a section while a calculation is
        // pending must not cancel its update. Stale revisions are ignored.
        if !pendingCalculation { scheduled?.cancel() }
        if parsed != revision {
            if markdown && !large { model = (try? .parse(source)) ?? Markdown() }
            parsed = revision
        }
    }

    private func scheduleParse() {
        scheduled?.cancel()
        guard !large else {
            visibleStyled = nil
            styleVisible()
            return
        }
        let value = source
        let stamp = revision
        let isMD = markdown
        let job = DispatchWorkItem { [weak self] in
            let doc = isMD ? (try? Markdown.parse(value)) ?? Markdown() : Markdown()
            DispatchQueue.main.async {
                guard let self, self.revision == stamp, !self.text.hasMarkedText() else { return }
                self.model = doc
                self.parsed = stamp
                var selection = self.sourceSelection
                let corrected = self.recalculate(&selection)
                if corrected || !self.localTyping
                    || !self.repaintLines([self.editingLine].compactMap { $0 }, selection: selection)
                {
                    self.redraw(selection: selection)
                }
                if corrected { self.onChanged?(self.source) }
                self.localTyping = false
                self.suggestions.parsed()
            }
        }
        scheduled = job
        parseQueue.asyncAfter(deadline: .now() + (value.utf8.count > 64000 ? 0.22 : 0.075), execute: job)
    }

    private func registerEdit(_ range: NSRange, text inserted: String, typing: Bool = false, reveal: Bool = true) {
        let single =
            typing && range.length == 0 && inserted.units <= 16 && inserted.count == 1
            && !inserted.contains("\n") && !text.hasMarkedText()
        let now = ProcessInfo.processInfo.systemUptime
        if single, let patch = typingPatch, patch.range.end == range.location,
            now - patch.lastEdit < 1.1, patch.range.length < 256
        {
            patch.range.length += inserted.units
            patch.lastEdit = now
            return
        }
        let original = source.slice(range)
        undoDepth += undo.isUndoing ? -1 : 1
        let patch = TextPatch(NSRange(location: range.location, length: inserted.units))
        if !undo.isUndoing { patch.previous = latestPatch }
        latestPatch = patch
        typingPatch = single ? patch : nil
        let standalone = !undo.isUndoing && !undo.isRedoing && undo.groupingLevel == 0
        if standalone { undo.beginUndoGrouping() }
        undo.registerUndo(withTarget: self) { editor in
            // Restore derived values first so the original edit's offsets
            // are valid even if a result earlier in the note gained digits.
            editor.restoreCalculations(patch)
            editor.replace(
                patch.range, with: original, select: NSRange(location: range.end, length: 0), reveal: reveal)
            if editor.undo.isUndoing {
                // Two distinct edits may arrive before a parse. Undo then
                // computes the intermediate answers for the first time.
                // Both Undo and Redo leave that state via its original offsets.
                if let calculated = editor.latestPatch?.calculations, !calculated.isEmpty {
                    patch.previous?.calculations = calculated
                }
                editor.latestPatch = patch.previous
            }
        }
        undo.setActionName(typing ? "Typing" : "Edit")
        if standalone { undo.endUndoGrouping() }
    }

    private func shiftSourceMarkers(_ range: NSRange, by delta: Int) {
        if let code = editingCode {
            if range.location >= code.location && range.end <= code.end {
                editingCode = NSRange(location: code.location, length: code.length + delta)
            } else {
                editingCode = nil
            }
        }
        for (id, position) in attachmentPositions {
            if range.end <= position.location {
                attachmentPositions[id] = NSRange(location: position.location + delta, length: position.length)
            } else if range.location < position.end {
                // If new input replaced part of the old selection, preserve
                // the input and insert the attachment after it.
                attachmentPositions[id] = NSRange(location: range.end + delta, length: 0)
            }
        }
        folds = Set(
            folds.compactMap { position in
                if range.includes(position) { return nil }
                return position >= range.end ? position + delta : position
            })
    }

    // Calculated values are ordinary text on disk. Only Tab-accepted
    // results are eligible, and every update belongs to its input's undo.
    @discardableResult private func recalculate(_ selection: inout NSRange) -> Bool {
        pendingCalculation = false
        guard hasCalculations, !large else { return false }
        let original = source.ns
        let changes = model.spans.filter {
            $0.kind == "mathResult" && $0.end <= original.length && original.substring(with: $0.range) != $0.arg
        }
        guard !changes.isEmpty else { return false }
        let buffer = NSMutableString(string: source)
        var low = selection.location
        var high = selection.end
        // Parser emits answer spans in source order. Apply in descending
        // order and store the inverse operations in their execution order.
        for edit in changes.reversed() {
            let delta = edit.arg.units - edit.range.length
            func moved(_ offset: Int) -> Int {
                if offset <= edit.start { return offset }
                if offset < edit.end { return edit.start + min(offset - edit.start, edit.arg.units) }
                return offset + delta
            }
            low = moved(low)
            high = moved(high)
            let after = NSRange(location: edit.start, length: edit.arg.units)
            latestPatch?.calculations.append((after, original.substring(with: edit.range)))
            shiftSourceMarkers(edit.range, by: delta)
            buffer.replaceCharacters(in: edit.range, with: edit.arg)
        }
        typingPatch = nil
        source = buffer as String
        positions = LineIndex(source)
        selection = NSRange(location: low, length: high - low)
        if editingLine != nil { editingLine = source.line(at: low) }
        revision += 1
        reconsiderSize()
        syncModel()
        return true
    }

    private func restoreCalculations(_ patch: TextPatch) {
        guard !patch.calculations.isEmpty else { return }
        let buffer = NSMutableString(string: source)
        for edit in patch.calculations.reversed() {
            shiftSourceMarkers(edit.range, by: edit.previous.units - edit.range.length)
            buffer.replaceCharacters(in: edit.range, with: edit.previous)
        }
        source = buffer as String
        positions = LineIndex(source)
    }

    // A file switch or quit can precede the background parse. Flush the
    // latest results before the storage layer finishes its coordinated write.
    func finishCalculations() {
        guard pendingCalculation, !large, !text.hasMarkedText() else { return }
        scheduled?.cancel()
        syncModel()
        var selection = sourceSelection
        if recalculate(&selection) {
            redraw(selection: selection)
            onChanged?(source)
        }
    }

    func replace(_ range: NSRange, with replacement: String, select: NSRange? = nil, reveal: Bool = true) {
        guard text.isEditable, range.end <= source.units, !replacement.utf8.contains(0) else { return }
        suggestions.dismiss()
        registerEdit(range, text: replacement, reveal: reveal)
        shiftSourceMarkers(range, by: replacement.units - range.length)
        positions.replace(range, with: replacement)
        source = source.replacing(range, with: replacement)
        revision += 1
        reconsiderSize()
        var selection = (select ?? NSRange(location: range.location + replacement.units, length: 0)).clamped(
            to: source.units)
        editingLine = reveal && live ? source.line(at: selection.location) : nil
        syncModel()
        recalculate(&selection)
        redraw(selection: selection)
        if reveal {
            window?.makeFirstResponder(text)
            text.scrollRangeToVisible(text.selectedRange())
        }
        onChanged?(source)
    }

    func focus(_ range: NSRange, edit: Bool = true, revealSyntax: Bool = false) {
        suggestions.dismiss()
        typingPatch = nil
        let r = range.clamped(to: source.units)
        let canPatch = parsed == revision && folds.isEmpty
        let before = editingLine
        syncModel()
        for h in model.headings where h.body <= r.location && h.end > r.location { folds.remove(h.start) }
        editingLine = (edit || revealSyntax) && live ? source.line(at: r.location) : nil
        if canPatch && before == editingLine {
            updating = true
            text.setSelectedRange(projection.visibleRange(r).clamped(to: storage.length))
            setTypingStyle(at: r.location)
            updating = false
        } else if !canPatch || !repaintLines([before, editingLine].compactMap { $0 }, selection: r) {
            redraw(selection: r)
        }
        if edit { window?.makeFirstResponder(text) }
        text.scrollRangeToVisible(text.selectedRange())
    }

    /// Folder and Quick Open results can point into the front matter. Select
    /// the visible property there instead of expanding its YAML in the body.
    func selectSearchMatch(_ term: String) -> NSTextView? {
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let match = source.ns.range(of: term, options: options)
        guard match.location != NSNotFound else { return nil }
        if let panel = frontmatter, !panel.isHidden, match.end <= panel.header.units {
            let shown = panel.values.string.ns.range(of: term, options: options)
            if shown.location != NSNotFound {
                panel.values.setSelectedRange(shown)
                panel.values.scrollRangeToVisible(shown)
                window?.makeFirstResponder(panel.values)
                return panel.values
            }
        }
        focus(match)
        return text
    }

    func jump(_ fragment: String) {
        syncModel()
        let anchor = NoteAnchor(fragment)
        guard let range = anchor.locate(in: source, model: model) else {
            onNotice?("Couldn’t find “\(fragment)” in this note.")
            return
        }
        if case .grid = anchor, live {
            if case .grid(_, nil, nil) = anchor { window?.makeFirstResponder(text) }
            focus(NSRange(location: range.location, length: 0), edit: false)
            activeBlocks[range.location]?.jump(anchor)
            text.scrollRangeToVisible(projection.visibleRange(range))
        } else {
            focus(range)
            text.showFindIndicator(for: text.selectedRange())
        }
    }

    private var transferRange: NSRange {
        let selection = sourceSelection
        guard live && selection.length > 0 else { return selection }
        let current = parsed == revision ? model : (try? Markdown.parse(source)) ?? Markdown()
        return current.includingFormatting(selection).clamped(to: source.units)
    }
    func copySource() -> String {
        source.slice(transferRange)
    }
    func transferSelection(to pasteboard: NSPasteboard, cut: Bool) {
        let range = transferRange
        guard range.length > 0 else { return }
        pasteboard.clearContents()
        if pasteboard.setString(source.slice(range), forType: .string) && cut {
            replace(range, with: "")
        }
    }

    fileprivate func headingControl(at point: NSPoint) -> (Heading, NSRect)? {
        guard live, !updating, parsed == revision, !model.headings.isEmpty else { return nil }
        let origin = text.textContainerOrigin
        let left = origin.x - 22
        guard point.x >= left, point.x < origin.x, !text.hasMarkedText(),
            let layout = text.layoutManager, let container = text.textContainer
        else { return nil }
        let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: point.y - origin.y), in: container)
        guard glyph < layout.numberOfGlyphs else { return nil }
        var line = NSRange()
        let rect = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &line)
        let height = min(24, rect.height)
        let frame = NSRect(x: left, y: round(origin.y + rect.midY - height / 2), width: 22, height: height)
        guard frame.contains(point) else { return nil }
        // Match the first *visual* line of a real heading. A folded child's
        // source offset can map to the same glyph as its parent's disclosure.
        let shown = layout.characterIndexForGlyph(at: line.location)
        guard projection.at(shown)?.kind != "fold" else { return nil }
        let raw = projection.rawOffset(shown)
        var low = 0
        var high = model.headings.count
        while low < high {
            let mid = (low + high) / 2
            if model.headings[mid].start <= raw { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let heading = model.headings[low - 1]
        guard raw < heading.body, projection.visibleOffset(heading.start) == shown, heading.end > heading.body,
            source.ns.rangeOfCharacter(
                from: CharacterSet.whitespacesAndNewlines.inverted,
                range: NSRange(location: heading.body, length: heading.end - heading.body)
            ).location != NSNotFound
        else { return nil }
        return (heading, frame)
    }

    func handleClick(_ event: NSEvent) -> Bool {
        guard let manager = text.layoutManager, let container = text.textContainer, !projection.display.isEmpty else {
            return false
        }
        var pt = text.convert(event.locationInWindow, from: nil)
        pt.x -= text.textContainerOrigin.x
        pt.y -= text.textContainerOrigin.y
        let glyph = manager.glyphIndex(for: pt, in: container)
        guard glyph < manager.numberOfGlyphs else { return false }
        let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard rect.insetBy(dx: -1, dy: -2).contains(pt) else { return false }
        let index = manager.characterIndexForGlyph(at: glyph)
        if let c = projection.at(index) {
            if c.kind == "fold" {
                if let heading = model.headings.first(where: { $0.body == c.raw.location }) {
                    toggle(heading)
                }
                return true
            }
            if c.kind == "task" {
                let mark = NSRange(location: c.raw.end - 2, length: 1)
                replace(mark, with: source.slice(mark) == " " ? "x" : " ", reveal: false)
                return true
            }
        }
        let raw = projection.rawOffset(index)
        if parsed == revision && event.modifierFlags.contains(.command),
            let tag = model.spans.first(where: { $0.kind == "tag" && $0.range.includes(raw) })
        {
            onSearch?(tag.arg)
            return true
        }
        if parsed == revision, let link = model.links.first(where: { $0.range.includes(raw) }),
            event.modifierFlags.contains(.command)
                || (live && editingLine?.includes(raw) != true && !event.modifierFlags.contains(.option))
        {
            onOpen?(link.target)
            return true
        }
        return false
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if markdown && !text.hasMarkedText() {
            if suggestions.handle(commandSelector) { return true }
            if commandSelector == #selector(NSResponder.insertBacktab(_:)) { return indentList(outdent: true) }
            if commandSelector == #selector(NSResponder.insertTab(_:)) { return indentList(outdent: false) }
        }
        // NSTextView beeps directly for certain boundary commands, before
        // the application gets a chance to handle an unclaimed key.
        if !text.hasMarkedText() && !text.playAlertSounds {
            let selection = text.selectedRange()
            switch commandSelector {
            case #selector(NSResponder.cancelOperation(_:)): return true
            case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteWordBackward(_:)):
                return selection.end == 0
            case #selector(NSResponder.deleteForward(_:)), #selector(NSResponder.deleteWordForward(_:)):
                return selection.location == storage.length
            default: break
            }
        }
        guard commandSelector == #selector(NSResponder.insertNewline(_:)), !text.hasMarkedText() else { return false }
        return continueLine()
    }

    // MARK: Markdown operations

    func toggle(_ heading: Heading) {
        let cursor = sourceSelection
        if folds.contains(heading.start) { folds.remove(heading.start) } else { folds.insert(heading.start) }
        let inside = cursor.location >= heading.body && cursor.location < heading.end
        editingLine = nil
        redraw(selection: inside ? NSRange(location: heading.start, length: 0) : cursor)
    }
    func foldCurrent() {
        syncModel()
        let cursor = sourceSelection.location
        if let h = model.headings.last(where: { $0.start <= cursor && $0.end >= cursor }) { toggle(h) }
    }
    func foldAll(_ fold: Bool) {
        syncModel()
        folds = fold ? Set(model.headings.map(\.start)) : []
        editingLine = nil
        redraw()
    }

    func markAttachmentPosition() -> UUID {
        let id = UUID()
        attachmentPositions[id] = sourceSelection
        return id
    }
    func insertAttachments(_ paths: [String], at id: UUID) {
        guard let range = attachmentPositions.removeValue(forKey: id), !paths.isEmpty else { return }
        let value = paths.map { "![[/\($0.wikiComponent)]]" }.joined(separator: "\n\n")
        insertBlock(value, at: range)
    }
    @discardableResult func insertBlock(_ value: String, at savedRange: NSRange? = nil) -> NSRange {
        let selection = sourceSelection
        let r = savedRange ?? selection
        let left = source.ns.substring(to: r.location)
        let right = source.ns.substring(from: r.end)
        let before = left.isEmpty || left.hasSuffix("\n\n") ? "" : left.hasSuffix("\n") ? "\n" : "\n\n"
        let after = right.hasPrefix("\n\n") ? "" : right.hasPrefix("\n") ? "\n" : "\n\n"
        let replacement = before + value + after
        var restore: NSRange?
        if savedRange != nil && selection != r {
            if selection.end <= r.location {
                restore = selection
            } else if selection.location >= r.end {
                restore = NSRange(location: selection.location + replacement.units - r.length, length: selection.length)
            }
        }
        replace(r, with: replacement, select: restore, reveal: false)
        if let restore, window?.firstResponder === text { focus(restore) }
        text.scrollRangeToVisible(text.selectedRange())
        return NSRange(location: r.location + before.units, length: value.units)
    }

    func insertTable() {
        insertBlock(
            "| Item | Quantity | Price | Total |\n| --- | ---: | ---: | ---: |\n| Example | 2 | 15 | =B1*C1 |\n| | | | =B2*C2 |"
        )
    }
    func insertCallout() {
        let chosen = source.slice(sourceSelection)
        guard
            let input = prompt(
                "Insert a callout", message: "Use an SF Symbol or emoji and a color name or hex value.",
                fields: [
                    PromptField("Title", "Note"), PromptField("Icon", "lightbulb.fill"),
                    PromptField("Color", "crystal"),
                    PromptField("Message", chosen.isEmpty ? "A thought to remember." : chosen),
                ], accept: "Insert")
        else { return }
        let body = input[3].replacingOccurrences(of: "\n", with: "\n> ")
        insertBlock("> [!note|\(input[1])|\(input[2])] \(input[0])\n> \(body)")
    }

    func followCurrentLink() {
        syncModel()
        let at = sourceSelection.location
        if let link = model.links.first(where: { $0.start <= at && at <= $0.end }) {
            onOpen?(link.target)
        } else {
            onNotice?("Place the cursor in a link to follow it.")
        }
    }
    func copyAnchor() {
        syncModel()
        copyString(
            NoteAnchor.link(path: path, source: source, selection: sourceSelection, model: model, positions: positions))
        onNotice?("Link copied")
    }
    func copyBlockLink() {
        syncModel()
        copyString(NoteAnchor.blockLink(path: path, source: source, at: sourceSelection.location, model: model))
        onNotice?("Block link copied")
    }
    func zoom(_ delta: CGFloat) {
        fontSize = delta == 0 ? 16.5 : min(34, max(12, fontSize + delta))
        redraw()
    }
}
