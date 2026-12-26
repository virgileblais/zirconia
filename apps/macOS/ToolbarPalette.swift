import AppKit
import ZirconiaEditor

/// A sheet disables its parent, including the toolbar we need to accept
/// drops. Keep a child panel directly below the active document's toolbar.
final class ToolbarPalette: NSPanel, NSWindowDelegate {
    private weak var strip: FormattingBar?
    private(set) var tiles = [ToolbarTile]()
    let reset = ActionButton(title: "Restore Defaults")
    let done = ActionButton(title: "Done")

    init(for strip: FormattingBar) {
        self.strip = strip
        let columns = 5
        let rows = (FormattingTool.allCases.count + columns - 1) / columns
        let area = NSRect(x: 0, y: 0, width: 624, height: 130 + CGFloat(rows) * 62)
        super.init(
            contentRect: area, styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "Customize Toolbar"
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isMovableByWindowBackground = true
        isOpaque = false
        backgroundColor = .clear
        delegate = self
        let glass = Glass(radius: 24)
        contentView = glass
        let body = glass.content
        let hint = label(
            "Drag a button to the toolbar. Drag a toolbar item out to remove it.", 13, .regular, .secondaryLabelColor)
        hint.alignment = .center
        body.addSubview(hint)
        hint.place(16, 36, area.width - 32, 19)

        for (index, tool) in FormattingTool.allCases.enumerated() {
            let tile = ToolbarTile(tool, strip: strip)
            body.addSubview(tile)
            tile.place(22 + CGFloat(index % columns) * 116, 66 + CGFloat(index / columns) * 62, 116, 60)
            tiles.append(tile)
        }
        reset.useBezel()
        reset.run = { [weak strip] in strip?.restoreDefaults() }
        done.useBezel()
        done.keyEquivalent = "\r"
        done.run = { [weak self] in self?.close() }
        body.add(reset, done)
        reset.place(22, area.height - 48, 146, 32)
        done.place(area.width - 102, area.height - 48, 80, 32)
    }

    func present(below parent: NSWindow) {
        let area = parent.convertToScreen(parent.contentLayoutRect)
        let origin = NSPoint(x: area.midX - frame.width / 2, y: area.maxY - frame.height - 12)
        setFrameOrigin(constrainFrameRect(NSRect(origin: origin, size: frame.size), to: parent.screen).origin)
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
    }

    override func cancelOperation(_ sender: Any?) { close() }
    func windowWillClose(_ notification: Notification) {
        parent?.removeChildWindow(self)
        strip?.didClose(self)
    }
}

final class ToolbarTile: ActionButton, NSDraggingSource {
    static let type = NSPasteboard.PasteboardType("com.virgileblais.Zirconia.formatting-tool")
    let tool: FormattingTool
    private var press: NSPoint?
    private weak var strip: FormattingBar?

    init(_ tool: FormattingTool, strip: FormattingBar) {
        self.tool = tool
        self.strip = strip
        super.init(title: tool.title, size: 19)
        font = .systemFont(ofSize: 11.5, weight: .medium)
        if let glyph = toolbarImage(tool, size: 18) {
            // Button cells place their labels relative to the image bounds.
            // Keep a common baseline for tall and short SF Symbols.
            let icon = NSImage(size: NSSize(width: 32, height: 24), flipped: false) { rect in
                let size = glyph.size
                let scale = min(1, rect.width / size.width, rect.height / size.height)
                let w = size.width * scale
                let h = size.height * scale
                glyph.draw(in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
                return true
            }
            icon.isTemplate = tool != .textColor
            image = icon
        }
        imagePosition = .imageAbove
        focusRingType = .default
        setAccessibilityHelp("Drag to position on the toolbar or press to add at the end.")
        run = { [weak strip] in strip?.appendOrReveal(tool) }
    }
    required init?(coder: NSCoder) { fatalError() }

    // NSButton normally tracks a press until mouse-up. Pass the initial
    // movement to AppKit's drag manager, while preserving click and keyboard activation.
    override func mouseDown(with event: NSEvent) {
        press = event.locationInWindow
        highlight(true)
    }
    override func mouseDragged(with event: NSEvent) {
        let point = event.locationInWindow
        guard let press, hypot(point.x - press.x, point.y - press.y) > 3 else { return }
        self.press = nil
        highlight(false)
        let value = NSPasteboardItem()
        value.setString(tool.rawValue, forType: Self.type)
        let item = NSDraggingItem(pasteboardWriter: value)
        let preview = NSImage(size: bounds.size)
        if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: bitmap)
            preview.addRepresentation(bitmap)
        }
        item.setDraggingFrame(bounds, contents: preview.isValid ? preview : image)
        beginDraggingSession(with: [item], event: event, source: self)
    }
    override func mouseUp(with event: NSEvent) {
        let clicked = press != nil && bounds.contains(convert(event.locationInWindow, from: nil))
        press = nil
        highlight(false)
        if clicked { performClick(nil) }
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation
    {
        context == .withinApplication ? .copy : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        strip?.clearInsertion()
    }
}
