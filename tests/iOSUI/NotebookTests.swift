import XCTest

@MainActor
final class NotebookTests: XCTestCase {
    private var app: XCUIApplication!
    private var editor: XCUIElement { app.textViews["editor"] }
    private var title: XCUIElement { app.buttons["document.menu"] }
    override func setUp() async throws {
        #if !targetEnvironment(simulator)
            throw XCTSkip("UI journeys use disposable iOS Simulator notebooks.")
        #endif
        continueAfterFailure = false
        // XCTest can interrupt a rotation test before its defer runs. A new
        // runner still inherits the simulator's last orientation.
        let device = XCUIDevice.shared
        if device.orientation.isLandscape { device.orientation = .portrait }
        app = XCUIApplication()
        app.launchEnvironment["ZIRCONIA_TEST_NOTEBOOK"] = UUID().uuidString
        if name.contains("Media") { app.launchEnvironment["ZIRCONIA_TEST_FILES"] = try await MediaFixtures.files() }
        var files = [String: Data]()
        if name.contains("FilePageAfterRefresh") {
            for index in 1...320 { files["Crystal \(index).md"] = Data() }
            files["Zircon 321.md"] = Data("Last note in the folder".utf8)
        }
        if name.contains("ParagraphAndTextLink") {
            files["Birefringence.txt"] = Data("Two rays".utf8)
        }
        if name.contains("TaskAndLink") {
            let input = "- [ ] Inspect sample\n[[/Research/Refraction.md|Open Refraction]]\n"
            files["Checklist.md"] = Data(input.utf8)
        }
        if !files.isEmpty {
            app.launchEnvironment["ZIRCONIA_TEST_FILES"] = String(
                decoding: try JSONEncoder().encode(files), as: UTF8.self)
        }
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 40))
    }
    override func tearDown() async throws {
        guard let app, let testRun, testRun.totalFailureCount > 0 else { return }
        print("Zirconia test app state", app.state.rawValue)
        guard app.state == .runningForeground else { return }
        // The CI console otherwise only reports a timed-out predicate.
        // Restrict diagnostics to the app's disposable notebook controls.
        if editor.exists, let value = editor.value as? String {
            print("Editor prefix", String(value.prefix(140)).debugDescription)
        }
        let controls = [
            "editor", "tabs", "document.menu", "document.more", "writing.done", "new.note",
            "quick.input", "audio.time", "audio.slider", "audio.play", "media.retry",
        ]
        for line in app.debugDescription.split(separator: "\n")
        where controls.contains(where: { line.contains("identifier: '\($0)'") }) {
            print(line.trimmingCharacters(in: .whitespaces).prefix(260))
        }
    }

    private func screenshot(_ name: String, landscape: Bool = false) {
        // On rotation the application capture can still use the portrait crop.
        let shot = XCTAttachment(screenshot: landscape ? XCUIScreen.main.screenshot() : app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    private func button(_ id: String) -> XCUIElement {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 6), id)
        return button
    }
    private func visibleButton(_ id: String) -> XCUIElement {
        let matches = app.buttons.matching(identifier: id)
        let visible = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                MainActor.assumeIsolated {
                    matches.allElementsBoundByIndex.contains { $0.isHittable }
                }
            }, object: app)
        XCTAssertEqual(XCTWaiter().wait(for: [visible], timeout: 10), .completed, id)
        return matches.allElementsBoundByIndex.first { $0.isHittable } ?? matches.firstMatch
    }

    private func waitForText(_ substring: String) {
        let match = NSPredicate(format: "value CONTAINS %@", substring)
        let expectation = XCTNSPredicateExpectation(predicate: match, object: editor)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 8), .completed)
    }
    func testNotebookSearchAndHistory() {
        waitForText("A glass prism")
        screenshot("Reading")
        button("quick.open").tap()
        let field = app.textFields["quick.input"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("Refraction")
        button("result.Research/Refraction.md").tap()
        waitForText("Light changes direction")
        button("history.back").tap()
        waitForText("A glass prism")
        button("history.forward").tap()
        waitForText("Light changes direction")
    }
    func testCreateRenameSaveAndReopen() {
        button("new.note").tap()
        waitForText("# ")
        XCTAssertTrue(app.buttons["writing.done"].waitForExistence(timeout: 6))
        editor.typeText("Summer light")
        waitForText("Summer light")
        editor.typeText("\n\n")
        editor.typeText("- Blue")
        waitForText("- Blue")
        editor.typeText("\n")
        editor.typeText("Green")
        waitForText("- Green")
        screenshot("Writing")
        button("writing.done").tap()
        XCTAssertTrue(title.wait(for: \.label, toEqual: "summer-light", timeout: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        waitForText("Summer light")
        waitForText("Green")
    }

    func testFormattingCalculationsAndCompletion() {
        button("new.note").tap()
        waitForText("# ")
        XCTAssertTrue(app.buttons["writing.done"].waitForExistence(timeout: 6))
        editor.typeText("Calculations")
        waitForText("Calculations")
        editor.typeText("\n\n")
        editor.typeText("12*8=")
        waitForText("12*8=")
        button("answer").tap()
        waitForText("12*8=96")
        editor.typeText("\n\n[[Refr")
        button("suggest.Research/Refraction.md").tap()
        waitForText("Refraction.md")
        editor.typeText("\n\n")
        button("format.bold").tap()
        waitForText("**text**")
        editor.typeText("Reflection")
        waitForText("**Reflection**")
        screenshot("Formatting")
        button("writing.undo").tap()
        waitForText("**text**")
    }

    func testSingleAndFolderReplacement() {
        button("document.more").tap()
        button("find.menu").tap()
        button("Find and Replace").tap()
        let query = app.textFields["find.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 6))
        query.tap()
        query.typeText("wavelength")
        let replacement = app.textFields["find.replacement"]
        replacement.tap()
        replacement.typeText("color")
        button("Replace All").tap()
        waitForText("Each color takes")
        button("Close Find").tap()
        button("document.more").tap()
        button("find.menu").tap()
        button("Replace in Folder").tap()
        let folderQuery = app.textFields["batch.query"]
        XCTAssertTrue(folderQuery.waitForExistence(timeout: 6))
        folderQuery.tap()
        folderQuery.typeText("prism")
        let folderReplacement = app.textFields["batch.replacement"]
        folderReplacement.tap()
        folderReplacement.typeText("lens")
        button("batch.preview").tap()
        let apply = button("batch.apply")
        screenshot("Review")
        apply.tap()
        button("Replace").tap()
        button("batch.undo").tap()
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Restored'")).firstMatch.waitForExistence(
                timeout: 10))
        button("Close").tap()
        waitForText("A glass prism")
    }

    func testCreationUndoAndRedo() {
        button("new.note").tap()
        waitForText("# ")
        button("writing.undo").tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 24))
        button("document.more").tap()
        button("Redo").tap()
        waitForText("# ")
        editor.typeText("Recreated")
        waitForText("Recreated")
    }

    func testRenameFromFileAndFolderLabels() {
        button("document.menu").tap()
        button("Show in Files").tap()
        for (path, x, original) in [
            ("Research", 97.0, "Research"), ("Research/Refraction.md", 112.0, "Refraction.md"),
        ] {
            let label = button("row." + path).coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: x, dy: 0))
            label.doubleTap()
            let name = app.alerts.textFields.firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.value as? String, original)
            app.alerts.buttons["Cancel"].firstMatch.tap()
        }
        let row = button("row.Research/Refraction.md")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 112, dy: 0)).tap()
        waitForText("Light changes direction")
    }

    func testRenameFavoriteAndOpenInNewTab() {
        button("document.menu").tap()
        button("Add to Favorites").tap()
        button("document.menu").tap()
        button("Rename").tap()
        let rename = app.alerts.textFields.firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 6))
        rename.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        rename.typeText("Study.md")
        // The keyboard can move the whole alert while text entry completes.
        waitForValue("Study.md", of: rename)
        app.alerts.buttons["Rename"].tap()
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Study", timeout: 7))
        button("document.menu").tap()
        button("Show in Files").tap()
        let favorite = button("row.Research/Study.md")
        screenshot("Sidebar")
        openInNewTab(favorite)
        waitForText("A glass prism")
        visibleButton("tabs").tap()
        XCTAssertTrue(app.buttons["Close Tab"].firstMatch.waitForExistence(timeout: 7))
        XCTAssertEqual(app.buttons.matching(identifier: "Close Tab").count, 2)
    }

    private func openInNewTab(_ row: XCUIElement) {
        // Reveal the two leading actions without triggering the full swipe.
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let end = row.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end)
        visibleButton("Open in New Tab").tap()
    }

    private func openNote(_ path: String) {
        button("quick.open").tap()
        let field = app.textFields["quick.input"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText((path as NSString).lastPathComponent.components(separatedBy: ".").first!)
        button("result." + path).tap()
    }
    func testFilePageAfterRefresh() {
        openNote("Zircon 321.md")
        waitForText("Last note in the folder")
        button("document.menu").tap()
        button("Show in Files").tap()
        let row = app.buttons["row.Zircon 321.md"].firstMatch
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
        button("files.options").tap()
        button("Refresh Index").tap()
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
        row.tap()
        waitForText("Last note in the folder")
    }

    func testOfflineDiagram() {
        openNote("Field notes.md")
        waitForText("Optical path")
        editor.swipeUp()
        button("diagram.open").tap()
        let source = app.textViews["diagram.text"]
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(app.images["diagram.preview"].firstMatch.waitForExistence(timeout: 15))
        screenshot("Diagram")
        source.tap()
        source.typeText(" ")
        button("diagram.save").tap()
        XCTAssertTrue(source.waitForNonExistence(timeout: 6))
        button("diagram.open").tap()
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        XCTAssertTrue((source.value as? String)?.contains("Prism") == true)
    }

    func testModelCamera() {
        openNote("Field notes.md")
        waitForText("Glass prism")
        button("model.align").tap()
        button("Front").tap()
        button("model.fit").tap()
        button("model.home").tap()
        screenshot("Model in note")
        openNote("Attachments/Prism.obj")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 7))
        button("model.cube").swipeLeft()
        button("model.fit").tap()
        screenshot("Standalone model")
    }

    func testEmbeddedMedia() {
        openNote("Media.md")
        waitForText("Media")
        XCTAssertTrue(button("audio.play").isEnabled)
        let elapsed = app.staticTexts["audio.time"].firstMatch
        XCTAssertTrue(elapsed.wait(for: \.label, toEqual: "0:01", timeout: 8))
        XCTAssertTrue(app.staticTexts["0:03"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["video.player"].firstMatch.waitForExistence(timeout: 10))
        let page = app.staticTexts["pdf.page"].firstMatch
        XCTAssertTrue(page.wait(for: \.label, toEqual: "Page 2 of 2", timeout: 10))
        screenshot("Local media")
        // A headless simulator can load and seek an AVPlayer even when
        // there is no audio device on the host to drive its output clock.
        let slider = app.sliders["audio.slider"]
        func seek(to fraction: CGFloat, expected: String) {
            slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5)).tap()
            XCTAssertTrue(elapsed.wait(for: \.label, toEqual: expected, timeout: 8))
        }
        seek(to: 0.65, expected: "0:02")
        seek(to: 0.98, expected: "0:03")
        seek(to: 0.02, expected: "0:01")
        // A swipe through the center can scroll the PDF instead of the note.
        // Start in the text margin and wait for the consent control to settle.
        let load = app.buttons["web.load"].firstMatch
        if !load.exists || !load.isHittable {
            let edge = 1 - 12 / editor.frame.width
            let start = editor.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.88))
            let end = editor.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.14))
            start.press(forDuration: 0.06, thenDragTo: end)
        }
        XCTAssertEqual(visibleButton("web.load").label, "Load Website")
        screenshot("Web consent")
    }

    private func waitForValue(_ expected: String, of view: XCUIElement) {
        let predicate = NSPredicate(format: "value == %@", expected)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: view)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 7), .completed)
    }

    // Match the narrow and centered reading margins in WritingView.
    private func textPoint(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        let width = editor.frame.width
        let inset = max(width < 600 ? 22.0 : 40.0, floor((width - 700) / 2))
        return editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: inset + x, dy: y))
    }

    func testParagraphAndTextLink() {
        openNote("Birefringence.txt")
        waitForText("Two rays")
        button("document.more").tap()
        button("Copy Link to Selection").tap()
        button("new.note").tap()
        waitForText("# ")
        XCTAssertTrue(app.buttons["writing.done"].waitForExistence(timeout: 6))
        editor.typeText("Twinning")
        waitForText("# Twinning")
        button("format.text").tap()
        button("Paragraph").tap()
        waitForValue("Twinning", of: editor)
        // Select the first word. Tapping empty space below the note may
        // leave the caret in place without opening the editing menu.
        textPoint(23, 29).doubleTap()
        let paste = element("Paste")
        XCTAssertTrue(paste.wait(for: \.isHittable, toEqual: true, timeout: 6))
        paste.tap()
        waitForValue("[[/Birefringence.txt#L1]]", of: editor)
    }

    func testPictureGestures() {
        let picture = app.descendants(matching: .any)["picture"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 12))
        XCTAssertEqual(picture.label, "A prism splits white light into a rainbow")
        picture.doubleTap()
        waitForValue("200%", of: picture)
        picture.doubleTap()
        waitForValue("100%", of: picture)
        picture.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(picture.waitForExistence(timeout: 5))
        XCTAssertEqual(picture.label, "Dispersion")
        picture.doubleTap()
        waitForValue("200%", of: picture)
        screenshot("SVG detail")
        button("history.back").tap()
        waitForText("A glass prism")
    }

    func testEmbedSize() {
        let picture = app.descendants(matching: .any)["picture"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 12))
        picture.press(forDuration: 1.1)
        button("embed.settings").tap()
        let width = app.textFields["embed.width"]
        XCTAssertTrue(width.waitForExistence(timeout: 5))
        width.tap()
        width.typeText("220")
        let save = button("embed.save")
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 5))
        save.tap()
        XCTAssertTrue(width.waitForNonExistence(timeout: 6))
        XCTAssertTrue(picture.waitForExistence(timeout: 8))
        XCTAssertEqual(picture.frame.width, 220, accuracy: 2)
        XCTAssertEqual(picture.label, "A prism splits white light into a rainbow")
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func openTable() {
        let inline = element("inline.B1")
        if !inline.exists || !inline.isHittable { editor.swipeUp() }
        XCTAssertTrue(inline.waitForExistence(timeout: 12))
        inline.tap()
        XCTAssertTrue(element("grid.B1").waitForExistence(timeout: 7))
    }

    func testResizeInlineTableWithoutOpeningIt() {
        let item = element("inline.A1")
        if !item.exists || !item.isHittable { editor.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 12))
        let header = element("inline.Column A")
        let before = item.frame.width
        let border = header.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5))
        border.press(forDuration: 0.08, thenDragTo: border.withOffset(CGVector(dx: 30, dy: 0)))
        XCTAssertEqual(item.frame.width, before + 30, accuracy: 4)
        header.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).doubleTap()
        XCTAssertLessThan(item.frame.width, before)
        let fitted = item.frame.width
        XCTAssertFalse(app.buttons["grid.done"].exists)
        item.tap()
        let enlarged = element("grid.A1")
        XCTAssertTrue(enlarged.waitForExistence(timeout: 8))
        XCTAssertEqual(enlarged.frame.width, fitted, accuracy: 1)
    }

    func testDragAndFitTableDividers() {
        openTable()
        let first = element("grid.A1")
        let before = first.frame.size
        let column = element("grid.Column A")
        let row = element("grid.Row 1")
        let right = column.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5))
        let bottom = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        right.press(forDuration: 0.08, thenDragTo: right.withOffset(CGVector(dx: 35, dy: 0)))
        bottom.press(forDuration: 0.08, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: 35)))
        XCTAssertEqual(first.frame.width, before.width + 35, accuracy: 4)
        XCTAssertEqual(first.frame.height, before.height + 35, accuracy: 4)
        XCTAssertEqual(element("grid.B1").frame.height, first.frame.height, accuracy: 1)
        XCTAssertEqual(element("grid.A2").frame.width, first.frame.width, accuracy: 1)
        column.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).doubleTap()
        XCTAssertLessThan(first.frame.width, before.width)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)).doubleTap()
        XCTAssertEqual(first.frame.height, before.height, accuracy: 1)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(button("grid.undo").isEnabled)
    }

    private func waitForCell(_ id: String, value: String, file: StaticString = #filePath, line: UInt = #line) {
        // A table update can replace the cell. Resolve its address and current
        // value together, allowing time for a slow simulator accessibility snapshot.
        let match = NSPredicate(format: "identifier == %@ AND value == %@", id, value)
        let cell = app.cells.matching(match).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 15), "Expected \(id) to contain \(value)", file: file, line: line)
    }

    func testFitTablePersistsInTheOpenNote() {
        openTable()
        let first = element("grid.A1")
        let before = first.frame.width
        button("grid.actions").tap()
        button("Fit Table to Contents").tap()
        let fitted = first.frame.width
        XCTAssertLessThan(fitted, before)
        waitForCell("grid.B1", value: "650")
        screenshot("Table fitted to contents")
        button("grid.done").tap()
        let inline = element("inline.A1")
        XCTAssertTrue(inline.waitForExistence(timeout: 8))
        XCTAssertEqual(inline.frame.width, fitted, accuracy: 1)
        openTable()
        XCTAssertEqual(first.frame.width, fitted, accuracy: 1)
    }

    func testTableEditingAndHistory() {
        openTable()
        waitForCell("grid.B1", value: "650")
        app.cells["grid.B1"].firstMatch.tap()
        let field = app.textFields["grid.value"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.typeText("600")
        button("grid.commit").tap()
        waitForCell("grid.B1", value: "600")
        waitForCell("grid.C1", value: "499.7")
        screenshot("Editing a table")
        button("grid.undo").tap()
        waitForCell("grid.B1", value: "650")
        button("grid.redo").tap()
        waitForCell("grid.C1", value: "499.7")
        button("grid.done").tap()
        waitForCell("inline.C1", value: "499.7")
        app.terminate()
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 16))
        openTable()
        waitForCell("grid.B1", value: "600")
    }

    func testTableRangeAndClipboard() {
        openTable()
        button("grid.range").tap()
        app.cells["grid.B2"].firstMatch.tap()
        button("grid.clipboard").tap()
        button("Copy").tap()
        button("grid.range").tap()
        app.cells["grid.A2"].firstMatch.tap()
        button("grid.clipboard").tap()
        button("Paste").tap()
        waitForCell("grid.A2", value: "650")
        waitForCell("grid.A3", value: "530")
        button("grid.rows").tap()
        button("Insert Row Below").tap()
        waitForCell("grid.A4", value: "530")
        button("grid.undo").tap()
        waitForCell("grid.A3", value: "530")
    }

    private func shortcut(_ key: String, shift: Bool = false) {
        let flags: XCUIElement.KeyModifierFlags = shift ? [.command, .shift] : .command
        app.typeKey(key, modifierFlags: flags)
    }

    func testKeyboardShortcuts() {
        _ = visibleButton("new.note")
        shortcut("n")
        waitForText("# ")
        XCTAssertTrue(app.buttons["writing.done"].waitForExistence(timeout: 6))
        editor.typeText("Violet\n\n")
        button("writing.done").tap()
        XCTAssertTrue(title.wait(for: \.label, toEqual: "violet", timeout: 8))
        shortcut("e", shift: true)
        waitForText("# Violet")
        shortcut("b")
        waitForText("**text**")
        shortcut("z")
        waitForValue("# Violet\n\n", of: editor)
        shortcut("z", shift: true)
        waitForText("**text**")
        shortcut("t")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        _ = visibleButton("New Note")
        shortcut("[", shift: true)
        waitForText("Violet")
        shortcut("p")
        XCTAssertTrue(app.textFields["quick.input"].firstMatch.waitForExistence(timeout: 7))
    }

    func testSwitchTabsWhileTyping() {
        // Start with touch to isolate tab switching from the launch-time
        // New Note shortcut exercised by testKeyboardShortcuts.
        visibleButton("new.note").tap()
        waitForText("# ")
        XCTAssertTrue(app.buttons["writing.done"].waitForExistence(timeout: 6))
        // Check the exact draft, including the ordinary t characters.
        let draft = "Blue\n\nLapis test."
        editor.typeText(draft)
        waitForValue(draft, of: editor)
        XCTAssertTrue(app.buttons["writing.done"].exists)

        if #available(iOS 27, *) {
            XCUIElement.perform(withKeyModifiers: .command) {
                editor.typeKey("t", modifierFlags: [])
            }
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
            shortcut("[", shift: true)
            waitForValue(draft, of: editor)
            shortcut("p")
        } else {
            // While the keyboard is up, XCUITest on 26.5 delivers a plain t
            // even with Command held. Exercise the touch route here. The
            // hosted test dispatches both shortcuts after typing on every OS.
            button("document.more").tap()
            button("New Tab").tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
            // A compact blank tab shows Files. A wide one shows the reader.
            let tabs = app.buttons["tabs"].firstMatch
            if tabs.exists && tabs.isHittable {
                tabs.tap()
            } else {
                visibleButton("Tabs").tap()
            }
            XCTAssertTrue(button("tab.1").isSelected)
            button("tab.0").tap()
            waitForValue(draft, of: editor)
            visibleButton("quick.open").tap()
        }
        XCTAssertTrue(app.textFields["quick.input"].firstMatch.waitForExistence(timeout: 7))
    }

    func testReaderZoomAfterQuickOpen() {
        let picture = element("picture")
        XCTAssertTrue(picture.waitForExistence(timeout: 12))
        button("quick.open").tap()
        let search = app.textFields["quick.input"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        button("Close").tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 8))
        _ = visibleButton("new.note")

        // The embedded picture moves down when the preceding text grows.
        // Its own magnification must stay unchanged while the reader zooms.
        let start = picture.frame.minY
        func waitForLayout(enlarged: Bool) {
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    MainActor.assumeIsolated {
                        let delta = picture.frame.minY - start
                        return enlarged ? delta > 1 : abs(delta) <= 1
                    }
                }, object: picture)
            XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 8), .completed)
            waitForValue("100%", of: picture)
        }
        func zoom(_ action: String) {
            button("document.more").tap()
            let control = button(action)
            if action == "Zoom In" { screenshot("Reader controls") }
            control.tap()
        }
        zoom("Zoom In")
        waitForLayout(enlarged: true)
        zoom("Reset Zoom")
        waitForLayout(enlarged: false)
        picture.doubleTap()
        waitForValue("200%", of: picture)
        zoom("Zoom Out")
        waitForValue("160%", of: picture)
        zoom("Reset Zoom")
        waitForValue("100%", of: picture)
    }

    func testRangeSelectionInFiles() {
        button("document.menu").tap()
        button("Show in Files").tap()
        button("files.options").tap()
        button("Select").tap()
        button("row.Research/Refraction.md").tap()
        let target = button("row.Research/Visible spectrum.md")
        XCUIElement.perform(withKeyModifiers: .shift) { target.tap() }
        XCTAssertTrue(app.navigationBars["3 Selected"].waitForExistence(timeout: 5))
        button("Done").tap()
        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 5))
    }

    func testCleanTabFollowsSavedChanges() {
        visibleButton("new.note").tap()
        waitForText("# ")
        editor.typeText("Twin\n\nOriginal")
        waitForText("Original")
        let done = button("writing.done")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 6))
        XCTAssertTrue(title.wait(for: \.label, toEqual: "twin", timeout: 8))
        button("document.menu").tap()
        button("Show in Files").tap()
        openInNewTab(visibleButton("row.twin.md"))
        waitForText("Original")
        editor.tap()
        editor.typeText("\n\nBoth views")
        waitForText("Both views")
        button("writing.done").tap()
        visibleButton("tabs").tap()
        XCTAssertTrue(button("tab.1").isSelected)
        button("tab.0").tap()
        waitForText("Both views")
        visibleButton("tabs").tap()
        XCTAssertTrue(button("tab.0").isSelected)
        XCTAssertEqual(app.buttons.matching(identifier: "Close Tab").count, 2)
    }

    func testHomeActions() throws {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func choose(_ actionID: String, label: String) throws {
            XCUIDevice.shared.press(.home)
            let icon = system.icons["Zirconia"].firstMatch
            if !icon.waitForExistence(timeout: 4) {
                system.swipeLeft()
            }
            try XCTSkipUnless(icon.waitForExistence(timeout: 6), "Zirconia isn't on this simulator's Home Screen.")
            icon.press(forDuration: 1)
            let action = system.buttons["com.virgileblais.Zirconia.ios." + actionID].firstMatch
            XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 12), label)
            XCTAssertEqual(action.label, label)
            action.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        }
        try choose("quickOpen", label: "Quick Open")
        XCTAssertTrue(app.textFields["quick.input"].firstMatch.waitForExistence(timeout: 8))
        button("Close").tap()
        try choose("newNote", label: "New Note")
        waitForText("# ")
        XCTAssertTrue(button("writing.done").exists)
    }

    func testKeepImageZoomWhenTextMoves() {
        let picture = element("picture")
        XCTAssertTrue(picture.waitForExistence(timeout: 12))
        picture.doubleTap()
        waitForValue("200%", of: picture)
        // Aim at the first line of the paragraph. Its last line can contain
        // the Visible spectrum link when the properties panel changes the width.
        let start = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0))
        start.withOffset(CGVector(dx: 0, dy: 92)).tap()
        XCTAssertTrue(button("writing.done").exists)
        editor.typeText("opal ")
        waitForText("opal")
        waitForValue("200%", of: picture)
        button("writing.done").tap()
        waitForValue("200%", of: picture)
    }

    func testEditPropertiesInLiveAndFileDetails() {
        let value = app.staticTexts["property.value.type"].firstMatch
        if !value.exists { button("properties.toggle").tap() }
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        value.doubleTap()
        let input = app.textFields["property.input"].firstMatch
        screenshot("Editing property value")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        input.typeText("Experiment")
        button("property.save").tap()
        XCTAssertTrue(value.wait(for: \.label, toEqual: "Experiment", timeout: 6))
        screenshot("Live properties")
        button("document.menu").tap()
        button("File Details").tap()
        XCTAssertTrue(app.navigationBars["File Details"].waitForExistence(timeout: 6))
        let key = app.staticTexts["property.name.type"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 6))
        key.doubleTap()
        screenshot("Editing property name")
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.typeText("other")
        button("property.cancel").tap()
        XCTAssertTrue(key.wait(for: \.label, toEqual: "type", timeout: 5))
        key.doubleTap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        input.typeText("category\n")
        XCTAssertTrue(app.staticTexts["property.name.category"].firstMatch.waitForExistence(timeout: 6))
        button("Edit Source").tap()
        waitForText("category: Experiment")
        waitForText("tags: [optics, light]")
    }

    func testLivePropertiesInLandscape() {
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .landscapeLeft
        let value = app.staticTexts["property.value.type"].firstMatch
        if !value.exists { button("properties.toggle").tap() }
        XCTAssertTrue(value.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let input = app.textFields["property.input"].firstMatch
        value.doubleTap()
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let cancel = button("property.cancel")
        let save = button("property.save")
        screenshot("Landscape property editor", landscape: true)
        XCTAssertTrue(cancel.isHittable)
        XCTAssertTrue(save.isHittable)
        cancel.tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 6))
        XCTAssertTrue(value.wait(for: \.isHittable, toEqual: true, timeout: 6))
        value.doubleTap()
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        input.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        input.typeText("Observation")
        waitForValue("Observation", of: input)
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 6))
        save.tap()
        XCTAssertTrue(value.wait(for: \.label, toEqual: "Observation", timeout: 6))
    }

    func testInvalidActionSoundPersists() {
        func setting() -> XCUIElement {
            button("document.more").tap()
            button("Settings").tap()
            let toggle = app.switches["settings.invalidActionSound"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 6))
            return toggle
        }
        let toggle = setting()
        let original = toggle.value as? String
        XCTAssertTrue(original == "0" || original == "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertNotEqual(toggle.value as? String, original)
        app.terminate()
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 16))
        let restored = setting()
        XCTAssertEqual(restored.value as? String, original == "0" ? "1" : "0")
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(restored.value as? String, original)
    }

    func testPropertiesAndPath() {
        button("document.menu").tap()
        button("File Details").tap()
        let folder = button("parent.Research")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Research note")).firstMatch
                .waitForExistence(timeout: 5))
        screenshot("Properties")
        folder.tap()
        XCTAssertTrue(button("row.Research/Refraction.md").exists)
    }

    func testUndoTypingOverHeadingPlaceholder() {
        button("new.note").tap()
        waitForText("# ")
        button("format.bold").tap()
        waitForText("**text**")
        editor.typeText("Blue")
        waitForText("**Blue**")
        XCTAssertTrue(title.wait(for: \.label, toEqual: "blue", timeout: 8))
        button("writing.undo").tap()
        waitForText("**text**")
    }

    func testLiveTaskAndLink() {
        openNote("Checklist.md")
        waitForText("Inspect sample")
        // The two-line fixture puts the task marker and link at the leading margin.
        textPoint(9, 29).tap()
        XCTAssertFalse(app.buttons["writing.done"].exists)
        button("document.more").tap()
        button("Raw").tap()
        waitForText("- [x] Inspect sample")
        waitForText("[[/Research/Refraction.md|Open Refraction]]")
        button("document.more").tap()
        button("Live").tap()
        let live = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "NOT (value CONTAINS %@)", "[["), object: editor)
        XCTAssertEqual(XCTWaiter().wait(for: [live], timeout: 6), .completed)
        textPoint(36, 54).tap()
        waitForText("Light changes direction")
        button("history.back").tap()
        waitForText("Inspect sample")
        button("document.more").tap()
        button("Raw").tap()
        waitForText("- [x] Inspect sample")
    }
}
