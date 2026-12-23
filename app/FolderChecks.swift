import AppKit

extension Verification {
    func eventually(
        _ name: String, attempts: Int = 100, _ condition: @escaping () -> Bool, then next: @escaping () -> Void
    ) {
        if condition() {
            check(true, name)
            next()
            return
        }
        if attempts == 0 {
            check(false, name)
            finish()
            return
        }
        after(0.05) { self.eventually(name, attempts: attempts - 1, condition, then: next) }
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
        sheet.find.stringValue = #"sample-(\d+)"#
        sheet.replacement.stringValue = "specimen-$1"
        sheet.options.mode = .regex
        sheet.include.stringValue = "Lab/**/*.md"
        sheet.exclude.stringValue = "**/Archive.md"
        sheet.preview.performClick(nil)
        eventually(
            "Stage exactly the included local files",
            {
                sheet.selected.count == 2 && sheet.detail.match?.replacement == "specimen-01" && sheet.apply.isEnabled
            }
        ) {
            self.check(paths.indices.allSatisfy { read($0) == input }, "Leave every file unchanged during preview")
            sheet.detail.next.performClick(nil)
            self.eventually(
                "Review the next occurrence without switching notes",
                { sheet.detail.match?.replacement == "specimen-02" }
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
                        "Apply only the checked file and offer undo",
                        {
                            !sheet.writing && sheet.apply.title == "Undo Changes" && sheet.apply.isEnabled
                        }
                    ) {
                        self.check(
                            read(0) == input.replacingOccurrences(of: "sample-", with: "specimen-")
                                && read(1) == input && read(2) == input,
                            "Respect file globs, captures and unchecked files")
                        sheet.apply.performClick(nil)
                        self.eventually(
                            "Finish undo before allowing another preview", { !sheet.writing && sheet.preview.isEnabled }
                        ) {
                            self.check(
                                paths.indices.allSatisfy { read($0) == input } && self.app.pendingFileOperations == 0,
                                "Restore all source bytes and release the window")
                            sheet.preview.performClick(nil)
                            self.eventually("Refresh search after undo", { sheet.selected.count == 2 }) {
                                sheet.replacement.stringValue = "Unreviewed"
                                sheet.controlTextDidChange(
                                    Notification(name: NSControl.textDidChangeNotification, object: sheet.replacement))
                                self.check(
                                    sheet.files.isEmpty && !sheet.apply.isEnabled,
                                    "Invalidate preview when the template changes")
                                sheet.close.performClick(nil)
                                self.after(0.4) {
                                    self.check(self.app.window.attachedSheet == nil, "Close the search sheet")
                                    done()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
