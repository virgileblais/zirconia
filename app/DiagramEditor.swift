import AppKit

/// Keep intermediate Mermaid syntax in the sheet. Done replaces the original
/// block in a single note undo operation, even after many preview updates.
final class DiagramEditor: Panel, NSTextViewDelegate {
    let code = NSTextView()
    let preview = DiagramPreview()
    private let sourceLabel = label("Source", 12, .medium, .mutedInk)
    private let previewLabel = label("Preview", 12, .medium, .mutedInk)
    private let well = Panel(fill: .subtle, radius: 11)
    private let scroll = NSScrollView()
    private let hint = label("⌘↩  Done", 12, .regular, .mutedInk)
    let done = ActionButton(title: "Done", tip: "Apply diagram changes (⌘↩)", size: 13, weight: .medium)
    let cancel = ActionButton(title: "Cancel", tip: "Cancel", size: 13, weight: .medium)
    private let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var commit: ((String) -> Bool)?

    @discardableResult static func show(in window: NSWindow, source: String, commit: @escaping (String) -> Bool)
        -> DiagramEditor?
    {
        guard window.attachedSheet == nil else { return nil }
        let frame = NSRect(
            x: 0, y: 0, width: min(950, window.frame.width - 46), height: min(570, window.frame.height - 100))
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let editor = DiagramEditor(frame: frame)
        panel.contentMinSize = NSSize(width: 580, height: 350)
        panel.title = "Mermaid Diagram"
        panel.isReleasedWhenClosed = false
        panel.contentView = editor
        editor.commit = commit
        editor.code.string = source
        editor.refresh()
        panel.initialFirstResponder = editor.code
        window.beginSheet(panel)
        panel.makeFirstResponder(editor.code)
        return editor
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        fill = .windowBackgroundColor
        code.isRichText = false
        code.allowsUndo = true
        code.isAutomaticQuoteSubstitutionEnabled = false
        code.isAutomaticDashSubstitutionEnabled = false
        code.isAutomaticTextReplacementEnabled = false
        code.isAutomaticSpellingCorrectionEnabled = false
        code.isContinuousSpellCheckingEnabled = false
        code.textContainerInset = NSSize(width: 10, height: 13)
        code.minSize = NSSize(width: 0, height: 0)
        code.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        code.isVerticallyResizable = true
        code.isHorizontallyResizable = false
        code.textContainer?.widthTracksTextView = true
        code.autoresizingMask = [.width]
        code.font = font
        code.drawsBackground = false
        code.setAccessibilityLabel("Mermaid source")
        code.delegate = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = code
        well.addSubview(scroll)
        preview.fill = .page
        preview.radius = 11
        preview.stroke = .hairline
        for button in [cancel, done] {
            button.bezelStyle = .glass
            button.isBordered = true
        }
        cancel.keyEquivalent = "\u{1b}"
        done.keyEquivalent = "\r"
        done.keyEquivalentModifierMask = [.command]
        cancel.run = { [weak self] in self?.end(.cancel) }
        done.run = { [weak self] in self?.end(.OK) }
        add(sourceLabel, previewLabel, well, preview, hint, cancel, done)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func end(_ response: NSApplication.ModalResponse) {
        guard let window, let parent = window.sheetParent else { return }
        // A sibling tab or a sync provider may have replaced the editor's
        // source. Validate and apply together before dismissing the draft.
        if response == .OK && commit?(code.string) != true {
            commit = nil
            hint.stringValue = "The note changed. Copy your draft before closing."
            hint.textColor = .systemOrange
            done.title = "Copy Draft"
            done.toolTip = "Copy Mermaid source (⌘↩)"
            done.run = { [weak self] in
                if let self { copyString(self.code.string) }
            }
            cancel.title = "Close"
            return
        }
        commit = nil
        parent.endSheet(window, returnCode: response)
    }
    func textDidChange(_ notification: Notification) { refresh() }
    private func refresh() {
        guard !code.hasMarkedText(), let storage = code.textStorage else { return }
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.addAttributes([.foregroundColor: NSColor.ink, .font: font], range: all)
        if storage.length < 100_000 { CodeInk.color(storage, range: all, language: "mermaid") }
        storage.endEditing()
        code.typingAttributes = [.foregroundColor: NSColor.ink, .font: font]
        preview.show(code.string, debounce: true)
        done.isEnabled = !code.string.trimmed.isEmpty
    }
    override func layout() {
        super.layout()
        let left = floor((bounds.width - 52) * 0.43)
        let right = left + 34
        let height = bounds.height - 104
        sourceLabel.place(22, 12, left - 4, 18)
        previewLabel.place(right + 2, 12, 160, 18)
        well.place(18, 38, left, height)
        scroll.place(2, 3, left - 4, height - 6)
        code.setFrameSize(
            NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, code.frame.height)))
        preview.place(right, 38, bounds.width - right - 18, height)
        hint.place(20, bounds.height - 42, bounds.width - 236, 19)
        cancel.place(bounds.width - 210, bounds.height - 50, 92, 33)
        done.place(bounds.width - 110, bounds.height - 50, 92, 33)
    }
}
