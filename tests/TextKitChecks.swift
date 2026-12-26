import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

/// Measure the same attributed runs and line fragments as the editor without
/// starting an application, opening a window or posting input events.
enum TextKitChecks {
    static func run() throws {
        precondition(NSApp == nil)
        for size: CGFloat in [13, 16.5, 24] {
            let style = EditorStyle(size: size, live: true)
            try checkTasks(style)
            try checkRules(style)
            try checkStyles(style)
            for source in ["# Test\n\n\n\nBody", "Body\n\n\n", "\n\n# To Do", "- Test\n\nBody", "\n\n\n"] {
                let model = try Markdown.parse(source)
                for (i, unit) in source.utf16.enumerated() where unit == 10 {
                    if i > 0 && source.ns.character(at: i - 1) != 10 { continue }
                    let line = source.line(at: i)
                    let projected = Projection(source: source, model: model, live: true, active: line, folded: [])
                    for fragment in [nil, line] {
                        let rendered = style.styled(
                            projection: projected, model: model, active: line, markdown: true, ext: "md",
                            fragment: fragment)
                        let position = fragment == nil ? projected.visibleOffset(i) : 0
                        let height = try lineHeight(rendered, at: position, body: style.body)
                        let normal = try lineHeight(
                            NSAttributedString(string: "Body\n", attributes: style.typing),
                            at: 0, body: style.body)
                        guard abs(height - normal) < 0.5 else {
                            throw AppError("Blank line height \(height) differs from body height \(normal)")
                        }
                    }
                }
            }
        }
        precondition(NSApp == nil)
        print("TextKit checks passed without a window")
    }

    private static func checkRules(_ style: EditorStyle) throws {
        let source = "Above\n\n---\n\nBelow"
        let model = try Markdown.parse(source)
        let projected = Projection(source: source, model: model, live: true, active: nil, folded: [])
        let rule = projected.changes.first { $0.kind == "rule" }!
        precondition(rule.visible.length == 1 && source.slice(projected.rawRange(rule.visible)) == "---")
        let value = style.styled(projection: projected, model: model, active: nil, markdown: true, ext: "md")
        let storage = NSTextStorage(attributedString: value)
        let layout = NSLayoutManager()
        let container = NSTextContainer()
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        for width: CGFloat in [175, 730, 420] {
            container.containerSize = NSSize(width: width, height: 2000)
            layout.ensureLayout(for: container)
            let glyph = layout.glyphIndexForCharacter(at: rule.visible.location)
            let rect = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            guard abs(rect.width - width) <= 1 else { throw AppError("Rule uses \(rect.width) of \(width) points") }
        }
        let editing = Projection(source: source, model: model, live: true, active: rule.raw, folded: [])
        precondition(editing.display == source)
    }

    private static func checkStyles(_ style: EditorStyle) throws {
        let source = "Use <span style=\"font-family:Menlo\"><span style=\"color:#198ACB\"><u>**ink**</u></span></span>."
        let model = try Markdown.parse(source)
        let projection = Projection(source: source, model: model, live: true, active: nil, folded: [])
        let t = style.styled(projection: projection, model: model, active: nil, markdown: true, ext: "md")
        precondition(t.string == "Use ink.")
        let font = t.attribute(.font, at: 5, effectiveRange: nil) as? NSFont
        precondition(font?.familyName == "Menlo" && font?.pointSize == style.size)
        precondition(NSFontManager.shared.traits(of: font!).contains(.boldFontMask))
        precondition(t.attribute(.underlineStyle, at: 5, effectiveRange: nil) != nil)
        precondition(t.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor == .hex(0x198ACB))
        let selection = source.ns.range(of: "ink")
        precondition(source.slice(model.includingFormatting(selection)) == String(source.dropFirst(4).dropLast()))
        precondition(model.includingFormatting(NSRange(location: selection.location, length: 1)).length == 1)
    }

    private static func checkTasks(_ style: EditorStyle) throws {
        let source = "- [ ] Open\n  - [x] Done\n- [X] Also done\n"
        let model = try Markdown.parse(source)
        let projected = Projection(source: source, model: model, live: true, active: nil, folded: [])
        let tasks = projected.changes.filter { $0.kind == "task" }
        precondition(tasks.count == 3)
        for (index, task) in tasks.enumerated() {
            precondition(task.visible.length == 1 && projected.rawRange(task.visible) == task.raw)
            precondition(source.slice(task.raw) == ["- [ ]", "- [x]", "- [X]"][index])
            let line = source.line(at: task.raw.location)
            for fragment in [nil, line] {
                let value = style.styled(
                    projection: projected, model: model, active: nil, markdown: true, ext: "md", fragment: fragment)
                let position = task.visible.location - (fragment == nil ? 0 : projected.visibleOffset(line.location))
                let marker = value.attribute(.attachment, at: position, effectiveRange: nil) as? NSTextAttachment
                let cell = marker?.attachmentCell as? TaskCheckbox
                precondition(cell?.checked == (index != 0))
                let height = try lineHeight(value, at: position, body: style.body)
                precondition(height >= style.body.capHeight)
            }
            let editing = Projection(source: source, model: model, live: true, active: line, folded: [])
            precondition(editing.display.contains(source.slice(line)))
        }
    }

    private static func lineHeight(_ value: NSAttributedString, at index: Int, body: NSFont) throws -> CGFloat {
        let storage = NSTextStorage(attributedString: value)
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: 400, height: 2000))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let font = storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont
        guard font == body else {
            throw AppError("Caret font \(font?.pointSize ?? 0) differs from body \(body.pointSize)")
        }
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).height
    }
}
