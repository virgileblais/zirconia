import AppKit
import ZirconiaShared

extension Verification {
    func eventually(
        _ name: String, _ condition: @autoclosure @escaping () -> Bool, then next: @escaping () -> Void
    ) {
        func poll(_ attempts: Int) {
            if condition() {
                check(true, name)
                next()
            } else if attempts == 0 {
                check(false, name)
                finish()
            } else {
                after(0.05) { poll(attempts - 1) }
            }
        }
        poll(100)
    }
    private func capture(_ sheet: NSView, as name: String) {
        sheet.layoutSubtreeIfNeeded()
        sheet.window?.displayIfNeeded()
        guard let bitmap = sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds) else { return }
        sheet.cacheDisplay(in: sheet.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(
            to: directory.appendingPathComponent(name + ".png"))
    }
    func testFolderReplacement(_ done: @escaping () -> Void) {
        let input = "# Spectrometer\n\nCalibrate using sample-01 and sample-02.\n"
        let dir = app.fixture.appendingPathComponent("Lab")
        let paths = ["Calibration.md", "October/Review.md", "Archive.md"]
        do {
            try FileManager.default.createDirectory(
                at: dir.appendingPathComponent("October"), withIntermediateDirectories: true)
            for name in paths {
                try input.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
        } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.app.editor.focus(input.ns.range(of: "Spectrometer"), edit: false)
            self.reviewFolderReplacement(input, dir: dir, paths: paths, done)
        }
        app.open("Lab/\(paths[0])")
    }

    private func reviewFolderReplacement(_ input: String, dir: URL, paths: [String], _ done: @escaping () -> Void) {
        let revised = input.replacingOccurrences(of: "sample-", with: "specimen-")
        let selection = app.editor.sourceSelection
        func read(_ index: Int) -> String? {
            try? String(contentsOf: dir.appendingPathComponent(paths[index]), encoding: .utf8)
        }
        guard performCommand("Edit", "Find and Replace in Folder…"),
            let sheet = app.window.attachedSheet?.contentView as? FolderReplace
        else {
            check(false, "Present the folder replace sheet")
            finish()
            return
        }
        check(
            sheet.window?.isOpaque == false && sheet.glass.contentView === sheet.find.superview
                && sheet.glass.contentView === sheet.detail.superview && sheet.glass.tintColor == nil,
            "Keep folder search and the change preview on the native glass surface")
        sheet.find.stringValue = #"sample-(\d+)"#
        sheet.replacement.stringValue = "specimen-$1"
        sheet.options.mode = .regex
        sheet.include.stringValue = "Lab/**/*.md"
        sheet.exclude.stringValue = "**/Archive.md"
        sheet.preview.performClick(nil)
        eventually(
            "Stage exactly the included local files",
            sheet.selected.count == 2 && sheet.detail.match?.replacement == "specimen-01" && sheet.apply.isEnabled
        ) {
            self.check(paths.indices.allSatisfy { read($0) == input }, "Leave every file unchanged during preview")
            sheet.detail.next.performClick(nil)
            self.eventually(
                "Review the next occurrence without switching notes", sheet.detail.match?.replacement == "specimen-02"
            ) {
                self.capture(sheet, as: "folder-find")
                sheet.window?.setContentSize(NSSize(width: 660, height: 420))
                self.after(0.1) {
                    self.capture(sheet, as: "folder-compact")
                    guard let row = sheet.table.view(atColumn: 0, row: 1, makeIfNecessary: true),
                        let checkbox = row.subviews.compactMap({ $0 as? NSButton }).first
                    else {
                        self.check(false, "Get a folder result checkbox")
                        self.finish()
                        return
                    }
                    checkbox.performClick(nil)
                    self.check(sheet.selected == [0], "Exclude a file using its checkbox")
                    sheet.apply.performClick(nil)
                    self.eventually(
                        "Refresh the checked file in the open editor and offer undo",
                        !sheet.writing && sheet.apply.title == "Undo Changes" && sheet.apply.isEnabled
                            && self.app.loaded && self.app.editor.source == revised
                    ) {
                        self.check(
                            read(0) == revised && read(1) == input && read(2) == input,
                            "Respect file globs, captures and unchecked files")
                        self.check(
                            self.app.editor.sourceSelection == selection
                                && self.app.window.attachedSheet === sheet.window
                                && !self.app.edited && self.app.current == "Lab/Calibration.md",
                            "Preserve the open sheet, selection and file name while refreshing the note")
                        sheet.apply.performClick(nil)
                        self.eventually(
                            "Show the undone text in the open editor",
                            !sheet.writing && sheet.preview.isEnabled && self.app.loaded
                                && self.app.editor.source == input
                        ) {
                            self.check(
                                paths.indices.allSatisfy { read($0) == input } && self.app.pendingFileOperations == 0,
                                "Restore all source bytes and release the window")
                            sheet.preview.performClick(nil)
                            self.eventually("Refresh search after undo", sheet.selected.count == 2) {
                                sheet.replacement.stringValue = "Unreviewed"
                                sheet.controlTextDidChange(
                                    Notification(name: NSControl.textDidChangeNotification, object: sheet.replacement))
                                self.check(
                                    sheet.files.isEmpty && !sheet.apply.isEnabled,
                                    "Invalidate preview when the template changes")
                                sheet.close.performClick(nil)
                                self.after(0.4) {
                                    self.check(self.app.window.attachedSheet == nil, "Close the search sheet")
                                    self.testFolderPages(done)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func testFolderPages(_ done: @escaping () -> Void) {
        let folder = "Daily [logs]"
        let dir = app.fixture.appendingPathComponent(folder)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<503 {
                let name = String(format: "%03d.md", i)
                try Data("Sample number \(i)\n".utf8).write(to: dir.appendingPathComponent(name))
            }
        } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        guard let sheet = app.findInFolder(folder) else {
            check(false, "Open a scoped folder preview")
            finish()
            return
        }
        sheet.window?.setContentSize(NSSize(width: 660, height: 420))
        sheet.find.stringValue = "Sample"
        sheet.replacement.stringValue = "Reading"
        sheet.preview.performClick(nil)
        eventually(
            "Limit the first preview page while finding further files",
            sheet.files.count == 500 && sheet.nextPage.isEnabled && !sheet.previousPage.isEnabled
                && sheet.detail.match != nil
        ) {
            self.capture(sheet, as: "folder-page")
            sheet.nextPage.performClick(nil)
            self.eventually(
                "Load the rest of the results by path",
                sheet.files.count == 3 && sheet.files.first?.path == "\(folder)/500.md" && !sheet.nextPage.isEnabled
            ) {
                sheet.apply.performClick(nil)
                self.eventually("Apply just the reviewed page", sheet.apply.title == "Undo Changes" && !sheet.writing) {
                    let last = try? String(contentsOf: dir.appendingPathComponent("502.md"), encoding: .utf8)
                    let first = try? String(contentsOf: dir.appendingPathComponent("000.md"), encoding: .utf8)
                    self.check(
                        first == "Sample number 0\n" && last == "Reading number 502\n",
                        "Never include files from another page")
                    sheet.apply.performClick(nil)
                    self.eventually(
                        "Keep page controls available after undo", !sheet.writing && sheet.previousPage.isEnabled
                    ) {
                        sheet.previousPage.performClick(nil)
                        self.eventually(
                            "Return to the first results page", sheet.files.count == 500 && sheet.nextPage.isEnabled
                        ) {
                            sheet.close.performClick(nil)
                            self.after(0.35, done)
                        }
                    }
                }
            }
        }
    }
}
