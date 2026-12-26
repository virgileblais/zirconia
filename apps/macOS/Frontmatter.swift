import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

private final class PropertyTextView: NSTextView {
    weak var panel: FrontmatterPanel?

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 2, let layout = layoutManager, let container = textContainer else {
            return super.mouseDown(with: event)
        }
        let point = convert(event.locationInWindow, from: nil)
        let glyph = layout.glyphIndex(for: point, in: container)
        guard glyph < layout.numberOfGlyphs,
            layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).insetBy(dx: -3, dy: 0).contains(point)
        else { return }
        panel?.edit(at: layout.characterIndexForGlyph(at: glyph))
    }
}

/// The card and the note have independent viewports. Only the card's values
/// scroll, so the heading stays in place on notes with many properties.
final class FrontmatterPanel: Panel, NSTextFieldDelegate {
    let header: String
    var onEdit: ((TextPatch) -> Void)?
    var onNotice: ((String) -> Void)?
    var pendingTop: CGFloat = 0
    let glass = Glass(radius: 20)
    private let icon = iconView("list.bullet.rectangle", .mutedInk, 15)
    private let title = label("Properties", 13, .semibold)
    private let divider = Panel(fill: .separatorColor)
    private let scroll = NSScrollView()
    let values: NSTextView = PropertyTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    private var targets: [(range: NSRange, field: Property, key: Bool)] = []
    private var editing: (draft: FrontmatterEdit, range: NSRange, original: NSAttributedString)?
    private(set) var input: NSTextField?
    private var measuredWidth: CGFloat = 0
    private var measuredHeight: CGFloat = 0

    init(header: String, fields: [Property]) {
        self.header = header
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Front matter")
        glass.pin(to: self)
        glass.content.clipsToBounds = true
        glass.content.add(icon, title, divider, scroll)
        values.setAccessibilityLabel("Properties")
        (values as? PropertyTextView)?.panel = self
        values.toolTip = "Double-click a name or value to edit it"
        values.isEditable = false
        values.isSelectable = true
        values.drawsBackground = false
        values.usesAdaptiveColorMappingForDarkAppearance = false
        values.textContainerInset = .zero
        values.textContainer?.lineFragmentPadding = 0
        values.textContainer?.widthTracksTextView = true
        values.isHorizontallyResizable = false
        values.isVerticallyResizable = true
        values.minSize = .zero
        values.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        values.textStorage?.setAttributedString(render(fields: fields))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = values
    }
    required init?(coder: NSCoder) { fatalError() }

    private func render(fields: [Property]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let source = header.ns
        let key = NSMutableParagraphStyle()
        key.paragraphSpacing = 2
        let value = NSMutableParagraphStyle()
        value.lineSpacing = 2
        value.paragraphSpacing = 12
        for (index, field) in fields.enumerated() {
            let item = FrontmatterItem(field, header: source)
            targets.append((NSRange(location: result.length, length: item.key.units), field, true))
            result.append(
                NSAttributedString(
                    string: item.key + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor.mutedInk,
                        .paragraphStyle: key,
                    ]))
            let displayed = item.value.isEmpty ? "—" : item.value
            targets.append((NSRange(location: result.length, length: displayed.units), field, false))
            result.append(
                NSAttributedString(
                    string: displayed + (index + 1 < fields.count ? "\n" : ""),
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13),
                        .foregroundColor: item.isTag ? NSColor.azure : .labelColor,
                        .paragraphStyle: value,
                    ]))
        }
        return result
    }

    fileprivate func edit(at offset: Int) {
        guard input == nil, let target = targets.first(where: { $0.range.includes(offset) }) else { return }
        let draft = FrontmatterEdit(header: header, field: target.field, key: target.key)
        let field = NSTextField(string: draft.text)
        field.setAccessibilityLabel(target.key ? "Property name" : target.field.key)
        field.font = .systemFont(ofSize: 13)
        field.usesSingleLineMode = target.key
        field.cell?.wraps = !target.key
        field.cell?.isScrollable = target.key
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        field.toolTip = "Return to save, Option-Return for a new line, Escape to cancel"
        editing = (draft, target.range, NSAttributedString(attributedString: values.attributedString()))
        input = field
        values.addSubview(field)
        measuredWidth = 0
        superview?.needsLayout = true
        superview?.layoutSubtreeIfNeeded()
        field.scrollToVisible(field.bounds)
        field.selectText(nil)
    }

    // Replace just the displayed value with a line tall enough for the
    // native field editor. Other properties can still wrap and scroll.
    private func reserveSpace(width: CGFloat) {
        guard let input, let editing else { return }
        let text = input.currentEditor()?.string ?? input.stringValue
        let size = (text + " ").ns.boundingRect(
            with: NSSize(width: max(1, width - 18), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: input.font!])
        let height = max(24, ceil(size.height) + 8)
        let placeholder = NSMutableAttributedString(attributedString: editing.original)
        let style =
            (placeholder.attribute(.paragraphStyle, at: editing.range.location, effectiveRange: nil)
            as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.minimumLineHeight = height + 2
        placeholder.replaceCharacters(
            in: editing.range, with: NSAttributedString(string: "\u{200b}", attributes: [.paragraphStyle: style]))
        values.textStorage?.setAttributedString(placeholder)
        input.setFrameSize(NSSize(width: width, height: height))
    }

    @discardableResult func finishEditing(cancel: Bool = false) -> Bool {
        guard let editing, let input else { return true }
        let patch: TextPatch?
        do {
            patch = try cancel ? nil : editing.draft.patch(input.currentEditor()?.string ?? input.stringValue)
        } catch {
            onNotice?(error.localizedDescription)
            return false
        }
        self.editing = nil
        self.input = nil
        input.delegate = nil
        input.abortEditing()
        input.removeFromSuperview()
        values.textStorage?.setAttributedString(editing.original)
        measuredWidth = 0
        superview?.needsLayout = true
        if let patch { onEdit?(patch) }
        return true
    }

    func controlTextDidChange(_ obj: Notification) {
        measuredWidth = 0
        superview?.needsLayout = true
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        if !finishEditing() { input?.selectText(nil) }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertNewline(_:)):
            let host = window
            let target = (superview as? SourceEditor)?.text
            if finishEditing(cancel: command == #selector(NSResponder.cancelOperation(_:))) {
                host?.makeFirstResponder(target)
            }
            return true
        default: return false
        }
    }

    /// Return the space left for TextKit, including the editor's own margins.
    func position(in size: NSSize) -> CGFloat {
        let inset: CGFloat = size.width < 640 ? 8 : 14
        let width = min(268, max(168, floor(size.width * 0.24)), size.width - inset - 240)
        isHidden = width < 136 || size.height < 96
        guard !isHidden else { return size.width }
        let padding: CGFloat = width < 190 ? 12 : 16
        let inner = width - 2 * padding
        if inner != measuredWidth, let layout = values.layoutManager, let container = values.textContainer {
            values.setFrameSize(NSSize(width: inner, height: 1))
            reserveSpace(width: inner)
            layout.ensureLayout(for: container)
            if let input, let editing {
                let glyph = layout.glyphIndexForCharacter(at: editing.range.location)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                input.setFrameOrigin(NSPoint(x: 0, y: line.minY + 1))
            }
            measuredWidth = inner
            measuredHeight = ceil(layout.usedRect(for: container).maxY) + 2
        }
        let height = min(size.height - 2 * inset, 50 + measuredHeight + padding)
        place(size.width - width - inset, inset, width, height)
        icon.place(padding, 11, 17, 18)
        title.place(padding + 24, 10, inner - 24, 19)
        divider.place(padding, 38, inner, 1)
        scroll.place(padding, 50, inner, height - 50 - padding)
        values.place(0, 0, inner, measuredHeight)
        if pendingTop > 0 {
            values.scroll(NSPoint(x: 0, y: pendingTop))
            pendingTop = 0
        }
        return frame.minX - 6
    }
}
