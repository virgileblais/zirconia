import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

extension Verification {
    func testToolbarCustomization(_ toolbar: FormattingBar) {
        let more = toolbar.moreMenu()
        let item = more.indexOfItem(withTitle: "Customize Toolbar…")
        guard item >= 0, more.item(at: item)?.submenu == nil else {
            check(false, "Open customization directly without a checklist submenu")
            return
        }
        more.performActionForItem(at: item)
        guard let palette = toolbar.palette else {
            check(false, "Present a draggable formatting palette")
            return
        }
        app.window.contentView?.layoutSubtreeIfNeeded()
        check(
            palette.parent === app.window && app.window.attachedSheet == nil && palette.isVisible
                && palette.tiles.map(\.tool) == FormattingTool.allCases
                && palette.tiles.allSatisfy { !$0.title.isEmpty && $0.image != nil },
            "Offer every tool with an image and label while the real toolbar can still accept drops")
        let first = NSPoint(x: 5, y: FormattingLayout.height / 2)
        let outside = NSPoint(x: 5, y: -40)
        let old = toolbar.tools
        check(!toolbar.drop(.spacer, at: outside) && toolbar.tools == old, "Ignore a cancelled palette drag")
        toolbar.drop(.callout, at: first)
        toolbar.drop(.spacer, at: first)
        toolbar.drop(.spacer, at: first)
        toolbar.drop(.separator, at: first)
        toolbar.drop(.bold, at: first)
        let saved = app.prefs.stringArray(forKey: "formattingToolbarItems")
        check(
            Array(toolbar.tools.prefix(5)) == [.bold, .separator, .spacer, .spacer, .callout]
                && toolbar.tools.filter { $0 == .bold }.count == 1
                && FormattingTool.restore(saved) == toolbar.tools,
            "Persist palette drops and move existing commands without duplication")
        palette.reset.performClick(nil)
        palette.done.performClick(nil)
        check(toolbar.tools == FormattingTool.standard && toolbar.palette == nil, "Reset and close customization")
        check(
            toolbar.buttons[.mermaid]?.image != nil && toolbar.submenu(.attachment)?.items.count == 3,
            "Give Mermaid a dedicated button outside the Embed menu")
    }

    func testSourceSelection() {
        let editor = app.editor
        let text = editor.text
        let toolbar = app.view.toolbar
        check(
            toolbar.submenu(.text)?.items.map(\.title) == ["Paragraph"] + (1...6).map { "Heading \($0)" }
                && toolbar.submenu(.list)?.items.map(\.title) == ["Bullet List", "Numbered List", "Checkbox List"],
            "Separate text styles from a single list menu")
        for (tool, expected) in [(FormattingTool.quote, "> x"), (.superscript, "^x^"), (.subscriptText, "~x~")] {
            editor.load("x", path: "Formatting.md", live: true)
            editor.focus(NSRange(location: 0, length: 1))
            toolbar.buttons[tool]?.performClick(nil)
            check(editor.source == expected, "Apply \(tool.title) from the main toolbar")
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let sample = "### Heading\n\nBefore **bold** and ==green:one\ntwo==.\n\n- Parent\n\t- Nested\n"
        editor.load(sample, path: "Editing.md", live: true)
        app.window.makeFirstResponder(text)
        editor.focus(NSRange(location: 3, length: 0))
        text.setSelectedRange(NSRange(location: 0, length: 3))
        editor.selectionSettled()
        editor.transferSelection(to: board, cut: false)
        check(
            text.selectedRange().length == 3 && board.string(forType: .string) == "###",
            "Keep an explicit selection of Markdown delimiters")
        editor.focus(NSRange(location: sample.units, length: 0))
        check(text.string.contains("• Parent\n\t• Nested"), "Render tab-indented bullets in Live mode")
        for token in ["one", "two"] {
            let range = text.string.ns.range(of: token)
            check(
                range.location != NSNotFound
                    && text.textStorage?.attribute(.backgroundColor, at: range.location, effectiveRange: nil) != nil,
                "Render highlight line \(token)")
        }
        text.setSelectedRange(text.string.ns.range(of: "bold"))
        editor.transferSelection(to: board, cut: true)
        check(
            board.string(forType: .string) == "**bold**"
                && editor.source == sample.replacingOccurrences(of: "**bold**", with: ""),
            "Cut the hidden opening and closing delimiters together")
        editor.undo.undo()
        check(editor.source == sample, "Undo a cut with its formatting")
        editor.setLive(false)
        text.setSelectedRange(sample.ns.range(of: "**bold**"))
        editor.setLive(true)
        editor.selectionSettled()
        check(editor.copySource() == "**bold**", "Preserve explicit source selection across mode changes")
        for (markup, visible) in [
            ("### C# ###", "C#"),
            ("[[File#Heading|label]]", "label"),
            ("[**bold link**](note.md)", "bold link"),
            ("==blue:first\nsecond==", "first\nsecond"),
            ("*one* and ~~two~~", "one and two"),
            ("***💎***", "💎"),
            ("Title\nand subtitle\n===", "Title\nand subtitle"),
            ("```txt\nA\nB\n```", "A\nB"),
        ] {
            let prefix = "Prologue\n\n"
            let suffix = "\n\nEpilogue"
            let source = prefix + markup + suffix
            editor.load(source, path: "Clipboard.md", live: true)
            let selection = text.string.ns.range(of: visible)
            guard selection.location != NSNotFound else {
                check(false, "Render \(markup.debugDescription) for selection")
                continue
            }
            text.setSelectedRange(selection)
            editor.selectionSettled()
            editor.transferSelection(to: board, cut: true)
            check(
                board.string(forType: .string) == markup && editor.source == prefix + suffix,
                "Cut the visible content with its complete \(markup.debugDescription) source")
            editor.undo.undo()
            check(editor.source == source, "Restore \(markup.debugDescription) with Undo")
        }
        for marker in ["**", "~~", "==", "__", "`", "^"] {
            editor.load("a 💎 b", path: "Wrap.mdx", live: true)
            editor.focus(editor.source.ns.range(of: "💎"))
            for key in marker { text.insertText(String(key), replacementRange: text.selectedRange()) }
            check(
                editor.source == "a \(marker)💎\(marker) b" && editor.source.slice(editor.sourceSelection) == "💎",
                "Enclose a Unicode selection with \(marker)")
        }
        for (indent, remaining) in [("\t\t", "\t"), ("    ", "  ")] {
            let base = "- Item\n  - Child\n"
            editor.load(base + indent + "- [ ] Task", path: "Tasks.md", live: true)
            editor.focus(NSRange(location: base.units + indent.units + 6, length: 0))
            text.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
            check(
                editor.source == base + remaining + "- [ ] Task"
                    && editor.sourceSelection.location == editor.source.ns.range(of: "Task").location,
                "Shift-Tab removes one list level and preserves the insertion point")
            text.doCommand(by: #selector(NSResponder.insertTab(_:)))
            check(editor.source == base + indent + "- [ ] Task", "Tab restores one list level")
        }
        editor.load("- First level", path: "Nested.md", live: true)
        editor.focus(NSRange(location: editor.source.units, length: 0))
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        check(
            editor.source == "- First level\n\t- " && text.string == "• First level\n\t- "
                && editor.model.headings.isEmpty,
            "Return then Tab keeps the parent visible as a list while the child is empty")
        text.insertText("S", replacementRange: text.selectedRange())
        editor.focus(editor.sourceSelection)
        check(text.string == "• First level\n\t- S", "Keep the bullet after the first child letter")
        editor.load("One two three", path: "Color.md", live: true)
        editor.focus(NSRange(location: 4, length: 3))
        let highlight = app.view.toolbar.highlight
        highlight.performClick(nil)
        check(editor.source == "One ==two== three", "Apply yellow on the first highlighter click")
        if let menu = highlight.menu, let index = menu.items.firstIndex(where: { $0.title == "Green" }) {
            menu.performActionForItem(at: index)
        }
        check(editor.source == "One ==green:two== three", "Replace the existing color through the context menu")
        editor.highlight("pink")
        check(editor.source == "One ==pink:two== three", "Choose a second color without nesting markers")
        editor.highlight(nil)
        check(editor.source == "One two three", "Clear the highlight while keeping the text")
        testTypingLayout()
        testSizingAfterEdits()
        editor.load("", path: "", live: false)
    }

    private func testTypingLayout() {
        let editor = app.editor
        let text = editor.text
        func font(at index: Int) -> NSFont? {
            guard let storage = text.textStorage, index >= 0 && index < storage.length else { return nil }
            return storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont
        }
        func type(_ value: String) {
            text.insertText(value, replacementRange: text.selectedRange())
        }
        func endOfTextY() -> CGFloat {
            guard let layout = text.layoutManager, let container = text.textContainer else { return -1 }
            layout.ensureLayout(for: container)
            return layout.extraLineFragmentRect.minY
        }
        for level in 1...6 {
            let marker = String(repeating: "#", count: level) + " "
            editor.load(marker, path: "Heading.md", live: true)
            editor.focus(NSRange(location: marker.units, length: 0))
            let title = font(at: 0)
            type("T")
            let first = font(at: marker.units)
            editor.focus(editor.sourceSelection)
            type("e")
            check(
                title != nil && first == title && font(at: marker.units + 1) == title,
                "Use H\(level) metrics on the insertion frame before and after parsing")
        }
        editor.load("Title\n===\n", path: "Underlined.md", live: true)
        editor.focus(NSRange(location: 5, length: 0))
        let underlined = font(at: 0)
        type("s")
        check(
            font(at: 5) == underlined && (underlined?.pointSize ?? 0) > editor.fontSize,
            "Retain the level of an underlined heading during typing")
        editor.load("", path: "Return.md", live: true)
        editor.focus(NSRange(location: 0, length: 0))
        for i in 1...3 {
            text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            let immediate = endOfTextY()
            editor.focus(editor.sourceSelection)
            let final = endOfTextY()
            check(
                immediate > 0 && abs(final - immediate) < 0.5,
                "Return \(i) places the caret at the final baseline (\(immediate) → \(final))")
        }
        for key in ["#", " ", "T"] { type(key) }
        let before = font(at: text.selectedRange().location - 1)
        editor.focus(editor.sourceSelection)
        check(
            before == font(at: text.selectedRange().location - 1) && (before?.pointSize ?? 0) > editor.fontSize,
            "Type a fresh H1 marker and title without waiting for a parse")
        text.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let y = endOfTextY()
        editor.focus(editor.sourceSelection)
        check(abs(endOfTextY() - y) < 0.5, "Return leaves the heading at its final line height")
        type("B")
        check(
            font(at: text.selectedRange().location - 1)?.pointSize == editor.fontSize,
            "Resume body text after a heading")
        editor.load("# Test\n\n\n- Test\n\n# Next", path: "Caret.md", live: true)
        for position in [7, 8, 7, 8] {
            editor.focus(NSRange(location: position, length: 0))
            check(
                (text.typingAttributes[.font] as? NSFont)?.pointSize == editor.fontSize
                    && font(at: text.selectedRange().location)?.pointSize == editor.fontSize,
                "Moving between blank lines retains a body-sized caret")
        }
        editor.focus(editor.source.ns.range(of: "- Test"))
        text.deleteBackward(nil)
        let blank = text.selectedRange().location
        let immediate = font(at: blank)
        editor.focus(editor.sourceSelection)
        check(
            immediate?.pointSize == editor.fontSize && immediate == font(at: text.selectedRange().location)
                && (text.typingAttributes[.font] as? NSFont)?.pointSize == editor.fontSize,
            "Deleting the contents of a list line keeps its caret height through the reparse")
        for (sample, live) in [("# Title", false), ("~~~md\n# Title", true)] {
            editor.load(sample, path: "Literal.md", live: live)
            editor.focus(NSRange(location: sample.units, length: 0))
            type("s")
            check(
                (font(at: text.selectedRange().location - 1)?.pointSize ?? .infinity) <= editor.fontSize,
                "Do not apply heading metrics inside \(live ? "a code fence" : "Raw mode")")
        }
    }

    private func testSizingAfterEdits() {
        let editor = app.editor
        let initial = "Brief **note**\n"
        let large = String(repeating: "A long paragraph with **Markdown** and 💎.\n", count: 26000)
        editor.load(initial, path: "Sizing.md", live: true)
        editor.focus(NSRange(location: initial.units, length: 0))
        editor.text.insertText(large, replacementRange: editor.text.selectedRange())
        check(
            editor.large && !editor.live && editor.text.string == initial + large
                && editor.sourceSelection.location == initial.units + large.units,
            "Switch a large paste to Raw with its source caret intact")
        editor.undo.undo()
        check(
            !editor.large && editor.live && editor.source == initial,
            "Undo across the large-file boundary and restore Live mode")
        editor.setLive(false)
        editor.replace(NSRange(location: 0, length: initial.units), with: large, reveal: false)
        check(editor.large && editor.text.string == large, "Limit layout after a large replacement")
        editor.undo.undo()
        check(
            !editor.live && !editor.large && editor.text.string == initial,
            "Retain an explicit Raw mode choice after undo")
    }
}
