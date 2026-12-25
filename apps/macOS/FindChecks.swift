import AppKit
import ZirconiaCore
import ZirconiaShared

extension Verification {
    func testReplacement(_ done: @escaping () -> Void) {
        let original = "# Replace\n\n🌋 **item-02** and item-14\nItem-15\nA different item\n"
        let path = "Replace.md"
        do {
            try original.write(to: app.fixture.appendingPathComponent(path), atomically: true, encoding: .utf8)
        } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.app.setLive(true)
            self.check(self.performCommand("Edit", "Find and Replace…"), "Open replacement from Edit")
            let find = self.app.view.find
            let editor = self.app.editor
            self.check(
                !find.isHidden && find.expanded && find.field.currentEditor() != nil,
                "Focus the find field with Replace visible")
            find.field.stringValue = #"item-(\d+)"#
            find.replacement.stringValue = "Batch $1"
            find.options.mode = .regex
            self.after(0.25) {
                self.check(
                    find.matchCount == 3 && editor.source.slice(editor.sourceSelection) == "item-02",
                    "Select the first capture after a surrogate pair and Markdown")
                let frame = find.convert(find.bounds, to: nil)
                let input = editor.scroll.contentView
                let top = input.convert(input.bounds, to: nil).maxY - editor.scroll.contentInsets.top
                self.check(
                    self.app.view.split?.document.topAlignedAccessoryViewControllers.first?.view === find
                        && find.glass.contentView === find.field.superview && find.glass.tintColor == nil
                        && find.replacementGlass.contentView === find.replacement.superview
                        && find.replaceOne.bezelStyle == .glass && find.replaceAll.bezelStyle == .glass
                        && abs(find.field.frame.midY - find.count.frame.midY) <= 1
                        && find.bounds.height == find.height && frame.minY >= top,
                    "Keep the visible search result below the native glass find accessory")
                self.snapshot("find", of: find)
                self.check(self.performCommand("Edit", "Find Previous"), "Navigate with the Edit menu")
                self.after(0.15) {
                    self.check(editor.source.slice(editor.sourceSelection) == "Item-15", "Wrap to the last match")
                    find.replaceOne.performClick(nil)
                    self.after(0.25) {
                        self.check(
                            editor.source == original.replacingOccurrences(of: "Item-15", with: "Batch 15")
                                && find.matchCount == 2,
                            "Expand captures for just the current match")
                        editor.undo.undo()
                        self.check(editor.source == original, "Undo Replace")
                        let switches = find.options.subviews.compactMap { $0 as? NSSegmentedControl }.first
                        switches?.setSelected(true, forSegment: 0)
                        if let switches { _ = switches.sendAction(switches.action, to: switches.target) }
                        self.check(
                            find.options.caseSensitive && !find.options.wholeWord,
                            "Change case matching independently with the native segments")
                        self.after(0.2) {
                            self.check(find.matchCount == 2, "Limit results to the chosen case")
                            find.replaceAll.performClick(nil)
                            self.after(0.25) {
                                self.check(
                                    editor.source == original.replacingOccurrences(of: "item-", with: "Batch "),
                                    "Replace all matching source text without dropping markup")
                                editor.undo.undo()
                                self.check(editor.source == original, "Undo Replace All in one step")
                                self.testFindValidation(done)
                            }
                        }
                    }
                }
            }
        }
        app.open(path)
    }

    private func testFindValidation(_ done: @escaping () -> Void) {
        let find = app.view.find
        find.field.stringValue = "["
        find.refresh()
        after(0.2) {
            self.check(
                !find.validationMessage.isEmpty && !find.replaceAll.isEnabled,
                "Explain an invalid regex and disable changes")
            find.field.stringValue = "item-??"
            find.replacement.stringValue = "part-$1$2"
            find.options.mode = .glob
            self.after(0.2) {
                self.check(find.validationMessage.isEmpty && find.matchCount == 2, "Recover with a content glob")
                find.replaceAll.performClick(nil)
                self.after(0.25) {
                    self.check(
                        self.app.editor.source.contains("🌋 **part-02** and part-14"),
                        "Expand glob captures in Live mode")
                    self.app.editor.undo.undo()
                    find.options.caseSensitive = false
                    find.options.mode = .text
                    find.field.stringValue = "item"
                    find.options.wholeWord = true
                    self.after(0.15) {
                        self.check(find.matchCount == 4, "Include hyphen-delimited words")
                        find.options.wholeWord = false
                        find.options.mode = .regex
                        find.refresh(edit: true, all: true)
                        self.app.didLoad = {
                            self.app.didLoad = nil
                            self.after(0.15) {
                                self.check(
                                    find.isHidden && self.app.editor.source.contains("The color of light")
                                        && !self.app.editor.source.contains("part-"),
                                    "Cancel pending replacement on navigation")
                                find.field.stringValue = ""
                                find.replacement.stringValue = ""
                                find.options.mode = .text
                                self.testFolderReplacement(done)
                            }
                        }
                        self.app.open(NotebookFixture.home)
                    }
                }
            }
        }
    }
}
