import AppKit

/// Measure the same attributed runs and line fragments as the editor without
/// starting an application, opening a window or posting input events.
enum TextKitChecks {
    static func run() throws {
        precondition(NSApp == nil)
        for size: CGFloat in [13, 16.5, 24] {
            let style = EditorStyle(size: size, live: true)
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
