import XCTest

@MainActor
final class NotebookTests: XCTestCase {
    private var app: XCUIApplication!
    private var editor: XCUIElement { app.textViews["editor"] }
    private var title: XCUIElement { app.buttons["document.menu"] }
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["ZIRCONIA_TEST_NOTEBOOK"] = UUID().uuidString
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 15))
    }
    private func screenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    private func button(_ id: String) -> XCUIElement {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 6), id)
        return button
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
        editor.typeText("Summer light\n\n- Blue\nGreen")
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
        editor.typeText("Calculations\n\n12*8=")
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
}
