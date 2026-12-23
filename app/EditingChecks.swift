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
        editor.load("", path: "", live: false)
    }
}
