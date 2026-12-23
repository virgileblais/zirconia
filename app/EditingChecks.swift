import AppKit

extension Verification {
    func testSourceSelection() {
        let editor = app.editor
        let text = editor.text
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
        testSizingAfterEdits()
        editor.load("", path: "", live: false)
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
