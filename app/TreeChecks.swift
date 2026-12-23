import AppKit

extension Verification {
    func testTreeEdits(_ done: @escaping () -> Void) {
        guard let vault = app.vault else {
            finish()
            return
        }
        let fm = FileManager.default
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: vault.url(path).path) }
        func typeName(_ name: String, cancel: Bool = false) {
            guard let field = self.app.nav.nameField, let editor = field.currentEditor() as? NSTextView else {
                self.check(false, "Focus the inline editor for \(name)")
                return
            }
            editor.insertText(name, replacementRange: editor.selectedRange())
            editor.doCommand(
                by: cancel ? #selector(NSResponder.cancelOperation(_:)) : #selector(NSResponder.insertNewline(_:)))
        }
        app.create(folder: true, in: "")
        check(exists("untitled-1") && app.window.attachedSheet == nil, "Immediately create a folder without a dialog")
        after(0.25) {
            self.check(
                self.app.nav.nameField?.currentEditor()?.selectedRange.length == "untitled-1".units,
                "Select the new folder name in the outline")
            self.snapshot("rename")
            typeName("Ideas")
            self.check(exists("Ideas") && !exists("untitled-1"), "Commit a folder name on Return")
            guard exists("Ideas") else {
                self.app.nav.cancelRename()
                done()
                return
            }
            try? Data("keep".utf8).write(to: vault.url("Ideas/untitled-1.md"))
            self.app.create(in: "Ideas")
            let path = "Ideas/untitled-2.md"
            self.check(
                exists(path) && (try? String(contentsOf: vault.url("Ideas/untitled-1.md"), encoding: .utf8)) == "keep",
                "Skip a conflicting untitled name without overwriting it")
            self.after(0.35) {
                self.check(
                    self.app.current == path && self.app.editor.source.isEmpty
                        && self.app.nav.nameField?.currentEditor()?.selectedRange
                            == NSRange(location: 0, length: "untitled-2".units),
                    "Reveal a new note in a collapsed folder and select only the stem")
                typeName("Light 💎")
                self.check(
                    exists("Ideas/Light 💎.md") && self.app.current == "Ideas/Light 💎.md",
                    "Rename a note in the tree and keep its extension")
                self.after(0.25) {
                    self.app.beginRename(Entry(path: self.app.current))
                    self.after(0.15) {
                        typeName("Discarded", cancel: true)
                        self.check(
                            exists("Ideas/Light 💎.md") && !exists("Ideas/Discarded.md") && !self.app.nav.isRenaming,
                            "Escape cancels an inline rename")
                        done()
                    }
                }
            }
        }
    }
}
