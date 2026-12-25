import AppKit
import ZirconiaCore
import ZirconiaShared

extension Verification {
    func testTreeEdits(_ done: @escaping () -> Void) {
        let item = Entry(path: "Trash check.md")
        let url = app.fixture.appendingPathComponent(item.path)
        let files = FileManager.default
        do {
            try Data("keep".utf8).write(to: url, options: .withoutOverwriting)
        } catch {
            check(false, error.localizedDescription)
            return finish()
        }
        let settings = app.manager.settings
        check(
            settings.frame.width >= settings.confirmTrash.intrinsicContentSize.width
                && settings.frame.height > settings.confirmTrash.intrinsicContentSize.height,
            "Fit the deletion preference in Settings")
        settings.confirmTrash.performClick(nil)
        app.trash([item])
        guard let sheet = app.window.attachedSheet else {
            check(false, "Ask before moving items to the Trash when enabled")
            return finish()
        }
        app.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        after(0.4) {
            self.check(files.fileExists(atPath: url.path), "Leave the file in place after cancelling deletion")
            let other = Entry(path: "Replace while confirming.md")
            let replaced = self.app.fixture.appendingPathComponent(other.path)
            try? Data().write(to: replaced, options: .withoutOverwriting)
            self.app.trash([item, other])
            guard let group = self.app.window.attachedSheet else {
                self.check(false, "Ask once for a group of files")
                return self.finish()
            }
            try? Data("replacement".utf8).write(to: replaced, options: .atomic)
            self.app.window.endSheet(group, returnCode: .alertFirstButtonReturn)
            self.after(0.4) {
                self.check(
                    files.fileExists(atPath: url.path) && (try? Data(contentsOf: replaced)) == Data("replacement".utf8),
                    "Cancel the entire deletion when a target was replaced during confirmation")
                settings.confirmTrash.performClick(nil)
                self.app.trash([item, other])
                self.check(
                    self.app.window.attachedSheet == nil && !files.fileExists(atPath: url.path)
                        && !files.fileExists(atPath: replaced.path),
                    "Move the group to the Trash immediately with confirmation disabled")
                self.testCreationUndo(done)
            }
        }
    }

    private func testCreationUndo(_ done: @escaping () -> Void) {
        let folder = "Undo creation"
        let path = app.fixture.appendingPathComponent(folder).path
        let files = FileManager.default
        app.window.makeFirstResponder(app.editor.text)
        app.create(folder: true, in: "", proposed: folder)
        app.prefs.confirmTrash = true
        guard performCommand("Edit", "Undo"), let sheet = app.window.attachedSheet else {
            check(false, "Undo creation uses the deletion preference")
            return finish()
        }
        app.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        after(0.4) {
            guard files.fileExists(atPath: path), self.performCommand("Edit", "Undo"),
                let retry = self.app.window.attachedSheet
            else {
                self.check(false, "Cancelling Undo keeps both the folder and the undo action")
                return self.finish()
            }
            self.app.window.endSheet(retry, returnCode: .alertFirstButtonReturn)
            self.after(0.4) {
                self.app.prefs.confirmTrash = false
                self.check(
                    !files.fileExists(atPath: path) && self.performCommand("Edit", "Redo")
                        && files.fileExists(atPath: path) && self.performCommand("Edit", "Undo")
                        && !files.fileExists(atPath: path),
                    "Undo, redo and undo folder creation through the Edit menu after cancelling once")
                self.testInlineNames(done)
            }
        }
    }

    private func testInlineNames(_ done: @escaping () -> Void) {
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
            self.snapshot("rename", of: self.app.nav)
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
                let editor = self.app.editor
                self.check(
                    self.app.current == path && editor.source == "# " && editor.text.string == "# "
                        && editor.sourceSelection == NSRange(location: 2, length: 0)
                        && self.app.window.firstResponder === editor.text && !self.app.nav.isRenaming
                        && (try? String(contentsOf: vault.url(path), encoding: .utf8)) == "# ",
                    "Put the new note's insertion point inside its empty H1")
                for key in "Foo Bar" {
                    editor.text.insertText(String(key), replacementRange: editor.text.selectedRange())
                }
                self.after(1) {
                    let named = "Ideas/foo-bar.md"
                    self.check(
                        exists(named) && !exists(path) && self.app.current == named
                            && (try? String(contentsOf: vault.url(named), encoding: .utf8)) == "# Foo Bar"
                            && self.app.window.firstResponder === editor.text && editor.sourceSelection.location == 9,
                        "Name the note from the typed H1 without leaving the editor")
                    self.app.beginRename(Entry(path: self.app.current))
                    self.after(0.2) {
                        typeName("Light 💎")
                        self.check(
                            exists("Ideas/Light 💎.md") && self.app.current == "Ideas/Light 💎.md",
                            "Rename a note explicitly in the tree and keep its extension")
                        self.app.beginRename(Entry(path: self.app.current))
                        self.after(0.2) {
                            typeName("Discarded", cancel: true)
                            self.check(
                                exists("Ideas/Light 💎.md") && !exists("Ideas/Discarded.md") && !self.app.nav.isRenaming,
                                "Escape cancels an inline rename")
                            self.testTreeMoves(done)
                        }
                    }
                }
            }
        }
    }
    private func testTreeMoves(_ done: @escaping () -> Void) {
        guard let vault = app.vault else {
            finish()
            return
        }
        let nav = app.nav
        let source = "Ideas/Light 💎.md"
        let destination = "Journal/Light 💎.md"
        let fm = FileManager.default
        nav.icons[source] = FileIcon(symbol: "bookmark", color: "yellow")
        let art = vault.url("Attachments/Dispersion.svg")
        let folder = Entry(path: "Ideas", directory: true)
        do {
            try app.iconPicker(for: Entry(path: source)).chooseImage(art)
            guard let data = nav.icons[source]?.imagePNG, let image = NSBitmapImageRep(data: data) else {
                throw AppError("Could not read the SVG icon")
            }
            check(image.pixelsWide == 64 && image.pixelsHigh == 64, "Render an SVG file icon at thumbnail size")
            let png = directory.appendingPathComponent("folder-icon.png")
            try data.write(to: png)
            try app.iconPicker(for: folder).chooseImage(png)
            try fm.removeItem(at: png)
            let encoded = app.prefs.data(forKey: app.key + "icons")
            let saved = encoded.flatMap { try? JSONDecoder().decode([String: FileIcon].self, from: $0) }
            check(
                saved?[folder.path]?.imagePNG != nil && saved?[source]?.imagePNG == data,
                "Store independent PNG and SVG icons without referencing the originals")
        } catch { check(false, error.localizedDescription) }
        app.favorite(source)
        check(
            nav.dropMoves([source], in: "Ideas") == nil && nav.dropMoves(["Ideas"], in: "Ideas") == nil,
            "Reject same-parent and recursive drag proposals")
        check(
            nav.drop([source], in: "Journal") && fm.fileExists(atPath: vault.url(destination).path)
                && !fm.fileExists(atPath: vault.url(source).path) && app.current == destination
                && nav.favorites.contains(destination) && nav.icons[destination]?.symbol == "bookmark"
                && nav.icons[destination]?.imagePNG != nil,
            "Drop the active note into a folder and retarget its favorite and icon")
        after(0.3) {
            self.check(
                nav.drop(["Ideas"], in: "Journal")
                    && nav.icons["Journal/Ideas"]?.imagePNG != nil
                    && fm.fileExists(atPath: vault.url("Journal/Ideas/untitled-1.md").path),
                "Drop a folder with its contents intact")
            self.after(0.3) {
                self.check(
                    nav.dropMoves(["Journal"], in: "Journal/Ideas") == nil,
                    "Reject moving a folder into a descendant")
                self.check(
                    nav.drop([destination], in: "") && self.app.current == "Light 💎.md", "Move a file to the root")
                self.after(0.25) { self.testSorting(done) }
            }
        }
    }
    private func testSorting(_ done: @escaping () -> Void) {
        let nav = app.nav
        let menu = nav.sortMenu()
        let desired = FileOrder(key: .modified, descending: true)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Date Modified"))
        let value = app.prefs.data(forKey: app.key + "fileOrder")
        check(
            nav.order == desired && value.flatMap { try? JSONDecoder().decode(FileOrder.self, from: $0) } == desired,
            "Remember date sorting for this folder")
        after(0.35) {
            let path = "Light 💎.md"
            let other = "Using Zirconia.md"
            let fm = FileManager.default
            guard let vault = self.app.vault else {
                self.finish()
                return
            }
            try? fm.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: vault.url(path).path)
            nav.refreshFolders(for: [path])
            self.after(0.25) {
                self.check(
                    (nav.row(for: path) ?? -1) > (nav.row(for: other) ?? Int.max),
                    "Reposition an older note without rebuilding the tree")
                try? fm.setAttributes(
                    [.modificationDate: Date().addingTimeInterval(300)], ofItemAtPath: vault.url(path).path)
                nav.refreshFolders(for: [path])
                self.after(0.25) {
                    self.check(
                        (nav.row(for: path) ?? Int.max) < (nav.row(for: other) ?? -1),
                        "Raise the most recently modified note")
                    nav.setOrder(FileOrder())
                    self.after(0.2) { self.testHeadingNames(done) }
                }
            }
        }
    }
    private func testHeadingNames(_ done: @escaping () -> Void) {
        guard let vault = app.vault, let file = app.file else {
            finish()
            return
        }
        let editor = app.editor
        let old = app.current
        let content = "## Start\n\n# **Prism** / fire\n\n# Second\n\nBody 💎"
        let name = "prism-fire.md"
        let selection = content.ns.range(of: "Body 💎")
        editor.replace(NSRange(location: 0, length: editor.source.units), with: content, select: selection)
        after(1) {
            self.check(
                self.app.current == name && editor.path == name && self.app.file === file && file.url == vault.url(name)
                    && (try? String(contentsOf: file.url, encoding: .utf8)) == content
                    && !FileManager.default.fileExists(atPath: vault.url(old).path),
                "A changed first H1 automatically names the Markdown file using its rendered text")
            self.check(
                editor.sourceSelection == selection && editor.undo.canUndo && self.app.nav.favorites.contains(name)
                    && self.app.nav.icons[name]?.imagePNG != nil,
                "Keep the selection, undo history, icon and favorite after automatic naming")
            editor.replace(editor.source.ns.range(of: "Second"), with: "Changed")
            self.check(self.app.flush() && self.app.current == name, "Editing a later H1 leaves the filename alone")
            let other = vault.url("using-zirconia.md")
            try? Data("Preserve this file".utf8).write(to: other, options: .withoutOverwriting)
            let original = try? Data(contentsOf: other)
            editor.replace(editor.source.ns.range(of: "**Prism** / fire"), with: "Using Zirconia")
            self.check(
                self.app.flush() && self.app.current == name && original != nil
                    && (try? Data(contentsOf: other)) == original,
                "A conflicting title never replaces another file")
            editor.undo.undo()
            editor.replace(editor.source.ns.range(of: "**Prism** / fire"), with: "Spectrum")
            self.check(
                self.app.flush() && self.app.current == "spectrum.md",
                "Finish a pending title move before leaving a note")
            editor.undo.undo()
            self.check(self.app.flush() && self.app.current == name, "Undo the heading and filename together")
            editor.replace(editor.source.ns.range(of: "Prism"), with: "PRISM")
            self.check(
                self.app.flush() && self.app.current == name
                    && self.app.file?.url.lastPathComponent == name,
                "Keep the same filename on a capitalization-only H1 edit")
            editor.undo.undo()
            self.check(self.app.flush() && self.app.current == name, "Undo a capitalization change")
            let long = String(repeating: "東", count: 200)
            self.check(
                (Markdown.filename(for: long, extension: "md")?.utf8.count ?? 0) == 255
                    && Markdown.filename(for: "...", extension: "md") == nil,
                "Keep names visible and within the filesystem byte limit")
            self.testIconPicker()
            done()
        }
    }
    private func testIconPicker() {
        let item = Entry(path: "Journal", directory: true)
        let picker = app.iconPicker(for: item)
        let panel = picker.view
        panel.frame.origin = NSPoint(x: 260, y: 145)
        (panel as? Panel)?.fill = .page
        (panel as? Panel)?.stroke = .hairline
        (panel as? Panel)?.radius = 15
        app.view.addSubview(panel)
        defer { panel.removeFromSuperview() }
        picker.choices.first(where: { $0.0 == "heart" })?.1.performClick(nil)
        picker.choose(color: "teal")
        check(
            app.nav.icons[item.path] == FileIcon(symbol: "heart", color: "teal") && picker.choices.count > 100,
            "Pick a symbol and color for a folder")
        snapshot("icons")
        picker.category.selectedSegment = 1
        picker.search.stringValue = "crystal"
        picker.reload()
        picker.choices.first?.1.performClick(nil)
        picker.well.color = .hex(0x193C6B)
        _ = picker.well.sendAction(picker.well.action, to: picker.well.target)
        check(
            app.nav.icons[item.path] == FileIcon(symbol: "💎", color: "#193C6B"), "Filter emoji and store a custom color"
        )
        try? picker.chooseImage(app.fixture.appendingPathComponent("Attachments/Dispersion.svg"))
        check(app.nav.icons[item.path]?.imagePNG != nil && !picker.well.isEnabled, "Keep original image colors")
        let before = app.nav.icons[item.path]
        let invalid: Void? = try? picker.chooseImage(app.fixture.appendingPathComponent("Using Zirconia.md"))
        check(
            invalid == nil && app.nav.icons[item.path] == before, "Reject an unreadable image without losing the icon")
        picker.reset.performClick(nil)
        check(app.nav.icons[item.path] == nil, "Reset the icon to the file type default")
    }
}
