import UIKit
import XCTest
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

@testable import ZirconiaIOS

@MainActor
final class WritingTests: XCTestCase {
    private var workspace: Workspace!
    private var tab: NoteTab!
    private var home: URL!

    private func ready<T>(_ lookup: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if let match = lookup() { return match }
            try await Task.sleep(for: .milliseconds(45))
        }
        return try XCTUnwrap(lookup())
    }

    override func setUp() async throws {
        #if !targetEnvironment(simulator)
            throw XCTSkip("Use a dedicated simulator only")
        #endif
        continueAfterFailure = false
        let identifier = try XCTUnwrap(ProcessInfo.processInfo.environment["ZIRCONIA_TEST_NOTEBOOK"])
        let commands: CommandView = try await ready {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .compactMap { CommandView.windows.object(forKey: $0) }.first
        }
        workspace = try XCTUnwrap(commands.workspace)
        tab = try await ready { self.workspace.booting ? nil : self.workspace.active }
        XCTAssertTrue(tab.book.local)
        home = tab.book.scope.url
        XCTAssertEqual(home.deletingLastPathComponent().lastPathComponent, identifier)
        XCTAssertEqual(home.lastPathComponent, "Notebook")
    }

    private func open(_ text: String) async throws -> WritingView {
        let name = "Scratch-\(UUID().uuidString).md"
        try Data(text.utf8).write(to: home.appending(path: name), options: .withoutOverwriting)
        await tab.open(name)
        XCTAssertEqual(tab.path, name)
        XCTAssertEqual(tab.buffer?.source, text)
        let editor: WritingView = try await ready {
            guard let view = self.tab.editorView, view.window?.isKeyWindow == true, view.buffer === self.tab.buffer,
                view.bounds.width > 0
            else { return nil }
            return view
        }
        _ = editor.resignFirstResponder()
        editor.layoutIfNeeded()
        tab.paint?(false)
        return editor
    }

    func testShiftSelectionKeepsTheAnchorAndClearsModifiersAfterEachTap() async throws {
        let browser = Workspace()
        browser.active = tab
        browser.expanded = ["Research"]
        let files = browser.files
        let vault = try XCTUnwrap(tab.book.vault)
        let original = tab.path
        await files.listing.load(TreeQuery(browser), book: tab.book, vault: vault)
        let first = Entry(path: "Research/Refraction.md")
        let middle = Entry(path: "Research/The color of light.md")
        let last = Entry(path: "Research/Visible spectrum.md")
        for (anchor, end) in [(first, last), (last, first)] {
            files.clear()
            files.selecting = true
            files.activate(anchor, in: browser)
            files.modifiers = .shift
            files.activate(end, in: browser)
            XCTAssertEqual(Set(files.selected.keys), [first.path, middle.path, last.path])
            XCTAssertTrue(files.modifiers.isEmpty)
            files.modifiers = .shift
            files.activate(middle, in: browser)
            XCTAssertEqual(Set(files.selected.keys), [anchor.path, middle.path])
            XCTAssertEqual(files.anchor, anchor.path)
            files.activate(end, in: browser)
            XCTAssertEqual(files.selected.count, 3)
            XCTAssertEqual(files.anchor, end.path)
            XCTAssertEqual(tab.path, original)
        }
    }

    func testInvalidActionFeedbackRespectsTheSetting() async throws {
        let name = "ZirconiaTest." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let view = try await open("Unchanged")
        var count = 0
        view.invalidAction = InvalidAction(preferences: defaults) { _ in count += 1 }
        view.selectedRange = NSRange(location: 0, length: 0)
        XCTAssertTrue(defaults.playAlertSounds)
        view.deleteBackward()
        view.copy(nil)
        XCTAssertFalse(view.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\0"))
        XCTAssertEqual(count, 3)
        defaults.playAlertSounds = false
        view.deleteBackward()
        view.cut(nil)
        XCTAssertFalse(view.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\0"))
        XCTAssertEqual(count, 3)
        XCTAssertEqual(tab.buffer?.source, "Unchanged")
        defaults.playAlertSounds = true
        view.deleteBackward()
        XCTAssertEqual(count, 4)
    }

    func testTableSizingIsLocalAndTracksUndoOfStructuralEdits() async throws {
        let source = "| Color | Value |\n| --- | ---: |\n| Red | 650 |\n| Blue | 470 |\n"
        _ = try await open(source)
        let buffer = try XCTUnwrap(tab.buffer)
        let block = try XCTUnwrap(buffer.commandModel.blocks.first { $0.kind == "table" })
        let sheet = try Sheet.read(buffer.source.slice(block.range))
        let grid = GridSession(tab: tab, buffer: buffer, block: block, sheet: sheet, cell: nil)
        grid.viewport = CGSize(width: 402, height: 650)
        grid.fit()
        XCTAssertEqual(buffer.source, source)
        XCTAssertFalse(buffer.canUndo)
        grid.sizing[.row(1)] = 102
        grid.sizing[.column(0)] = 184
        grid.apply("insertRow", row: 1)
        XCTAssertNil(grid.error)
        XCTAssertEqual(grid.sizing[.row(2)], 102)
        grid.apply("moveColumn", col: 0, target: 1)
        XCTAssertEqual(grid.sizing[.column(1)], 184)
        grid.history(redo: false)
        XCTAssertEqual(grid.sizing[.column(0)], 184)
        grid.history(redo: false)
        XCTAssertEqual(buffer.source, source)
        XCTAssertEqual(grid.sizing[.row(1)], 102)
        grid.history(redo: true)
        XCTAssertEqual(grid.sizing[.row(2)], 102)
        grid.rememberSizes()
        XCTAssertEqual(tab.sizing(for: grid.sheet, at: block.start), grid.sizing)
        XCTAssertTrue(tab.sizing(for: sheet, at: block.start).overrides.isEmpty)
    }

    func testDiscardedEditorKeepsVisibleEditorConnected() async throws {
        let editor = try await open("Visible")
        let buffer = try XCTUnwrap(tab.buffer)

        // A size class change can create and discard an extra editor for the same tab.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: .zero)
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let unused = WritingView(frame: .zero, textContainer: container)
        unused.configure(space: workspace, tab: tab, buffer: buffer)
        XCTAssertNil(unused.window)
        unused.detach()

        XCTAssertTrue(tab.editorView === editor)
        buffer.replace(NSRange(location: 0, length: 7), with: "Updated")
        XCTAssertEqual(editor.text, "Updated")
        XCTAssertTrue(editor.becomeFirstResponder())
        defer { _ = editor.resignFirstResponder() }
        XCTAssertTrue(tab.editing)
        tab.focus?(false)
        XCTAssertFalse(editor.isFirstResponder)
        XCTAssertFalse(tab.editing)
    }

    func testPropertyDraftPreservesHeaderSelectionAndUndo() async throws {
        let source = "---\ntype: 'Research' # keep\ntags: [blue, light]\n---\n## Findings\n\nBody"
        _ = try await open(source)
        let buffer = try XCTUnwrap(tab.buffer)
        let header = try XCTUnwrap(tab.properties)
        let first = try XCTUnwrap(header.fields.first)
        let body = source.ns.range(of: "Body")
        buffer.sourceSelection = body
        tab.beginProperty(first, key: false, in: header)
        XCTAssertEqual(tab.propertyDraft?.text, "Research")
        tab.propertyDraft?.text = "Today's note"
        XCTAssertTrue(tab.finishProperty())
        XCTAssertEqual(buffer.source, source.replacingOccurrences(of: "'Research'", with: "'Today''s note'"))
        XCTAssertEqual(buffer.source.slice(buffer.sourceSelection), "Body")
        workspace.undo()
        XCTAssertEqual(buffer.source, source)
        XCTAssertEqual(buffer.sourceSelection, body)
        tab.beginProperty(first, key: true, in: header)
        tab.propertyDraft?.text = "tags"
        XCTAssertFalse(tab.finishProperty())
        XCTAssertNotNil(tab.propertyDraft?.message)
        XCTAssertEqual(buffer.source, source)
        tab.propertyDraft?.text = "topic"
        XCTAssertTrue(tab.finishProperty())
        XCTAssertEqual(buffer.source, source.replacingOccurrences(of: "type:", with: "topic:"))
        let saved = await tab.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: home.appending(path: tab.path), encoding: .utf8), buffer.source)
    }

    func testPropertyDraftRejectsStaleChanges() async throws {
        let source = "---\nplaces:\n  - home\n  - work\n---\n# Body"
        _ = try await open(source)
        let buffer = try XCTUnwrap(tab.buffer)
        let header = try XCTUnwrap(tab.properties)
        tab.beginProperty(try XCTUnwrap(header.fields.first), key: false, in: header)
        let list = try XCTUnwrap(tab.propertyDraft?.text)
        XCTAssertTrue(list.contains("  - home"))
        tab.propertyDraft?.text = list.replacingOccurrences(of: "work", with: "school")
        buffer.replace(source.ns.range(of: "home"), with: "studio")
        XCTAssertFalse(tab.finishProperty())
        XCTAssertEqual(buffer.source, source.replacingOccurrences(of: "home", with: "studio"))
        tab.propertyDraft = nil
    }

    private func rename(_ entry: String, to name: String) async throws {
        workspace.files.rename = Entry(path: entry)
        workspace.files.name = name
        workspace.finishNaming()
        _ = try await ready { self.workspace.files.busy ? nil : true }
        XCTAssertNil(workspace.error)
    }

    func testRenameNewNoteKeepsExplicitNameAndUndo() async throws {
        await workspace.createNote()
        let suffix = Int.random(in: 1_000_000...9_999_999)
        let name = "API Notes_\(suffix)"
        let heading = "# API Notes \(suffix)"
        try await rename(tab.path, to: name)
        XCTAssertEqual(tab.path, name + ".md")
        XCTAssertEqual(tab.buffer?.source, heading)
        XCTAssertEqual(try String(contentsOf: home.appending(path: tab.path), encoding: .utf8), heading)
        workspace.undo()
        XCTAssertEqual(tab.buffer?.source, "# ")
        workspace.undo(redo: true)
        XCTAssertEqual(tab.buffer?.source, heading)
        let saved = await tab.save()
        XCTAssertTrue(saved)
        XCTAssertEqual(tab.path, name + ".md")
    }

    func testRenameClosedNotePreservesEncodingAndHeader() async throws {
        let suffix = Int.random(in: 1_000_000...9_999_999)
        let original = "untitled-\(suffix).md"
        let header = "\u{feff}---\r\ntags: [a]\r\n---\r\n"
        try Data((header + "Body").utf8).write(to: home.appending(path: original), options: .withoutOverwriting)
        let name = "API-notes-\(suffix)"
        try await rename(original, to: name)
        let stored = try Data(contentsOf: home.appending(path: name + ".md"))
        XCTAssertEqual(stored, Data((header + "# API Notes \(suffix)\r\n\r\nBody").utf8))
    }

    func testRenamingDuringAnEditSavesThePendingText() async throws {
        let suffix = Int.random(in: 1_000_000...9_999_999)
        let name = "Draft \(suffix).md"
        _ = try await open("# Existing\n")
        tab.buffer?.replace(NSRange(location: 2, length: 8), with: "Revised")
        try await rename(tab.path, to: name)
        XCTAssertEqual(tab.path, name)
        XCTAssertEqual(try String(contentsOf: home.appending(path: name), encoding: .utf8), "# Revised\n")
    }

    func testUnderlineWithoutAnInsertionCaret() async throws {
        let editor = try await open("Blue ink.")
        let commands = try XCTUnwrap(workspace.commands)
        commands.focusReader()
        let key: UIKeyCommand = try await ready {
            guard commands.isFirstResponder else { return nil }
            return editor.window?.rootViewController?.keyCommands?.first {
                $0.input == "u" && $0.modifierFlags == .command
            }
        }
        XCTAssertFalse(tab.editing)
        tab.buffer?.sourceSelection = NSRange(location: 5, length: 3)
        let action = try XCTUnwrap(key.action)
        XCTAssertTrue(UIApplication.shared.sendAction(action, to: nil, from: key, for: nil))
        XCTAssertEqual(tab.buffer?.source, "Blue <u>ink</u>.")
        workspace.undo()
        XCTAssertEqual(tab.buffer?.source, "Blue ink.")
    }

    func testLargeMarkdownKeepsViewportLayout() async throws {
        let source = String(repeating: "Paragraph with **text** and a [[link]].\n", count: 27_000)
        XCTAssertGreaterThan(source.utf8.count, PreparedSource.liveLimit)
        let editor = try await open(source)
        XCTAssertTrue(tab.raw)
        XCTAssertTrue(editor.layoutManager.allowsNonContiguousLayout)
        XCTAssertEqual(editor.textStorage.length, source.units)
    }

    func testPartialListStylesFromTheLiveSelection() async throws {
        let source = "- **One two**\n- **Three four**"
        let editor = try await open(source)
        let display = editor.textStorage.string
        XCTAssertEqual(display, "• One two\n• Three four")
        editor.selectedRange = display.ns.range(of: "two\n• Three")
        editor.textViewDidChangeSelection(editor)
        workspace.format(.bold)
        let buffer = try XCTUnwrap(tab.buffer)
        XCTAssertEqual(buffer.source, "- **One** two\n- Three **four**")
        XCTAssertEqual(buffer.source.slice(buffer.sourceSelection), "two\n- Three")
        workspace.undo()
        XCTAssertEqual(buffer.source, source)
    }

    func testToolbarUpgradeKeepsCustomLayouts() {
        let old =
            "text,bold,italic,list,link,highlight,attachment,separator,table,quote,callout,code,strike,"
            + "font,textColor,subscriptText,superscript,divider,mermaid,codeBlock,width"
        XCTAssertEqual(
            FormattingTool.decode(old),
            [.text, .font, .bold, .italic, .underline, .textColor, .highlight, .list])
        XCTAssertEqual(FormattingTool.decode("table,italic,highlight"), [.table, .italic, .highlight])
        XCTAssertTrue(FormattingTool.decode("").isEmpty)
    }

    func testStableLiveScrollRange() async throws {
        let source = (0..<130).map {
            "## Section \($0)\n\n- One\n- Two\n- Three\n\n" + String(repeating: "wrapped text ", count: 13) + "\n\n"
        }.joined()
        let editor = try await open(source)
        XCTAssertFalse(editor.layoutManager.allowsNonContiguousLayout)
        editor.layoutIfNeeded()
        let height = editor.contentSize.height
        XCTAssertGreaterThan(height, editor.bounds.height * 4)
        let top = -editor.adjustedContentInset.top
        let bottom = height - editor.bounds.height + editor.adjustedContentInset.bottom
        for fraction: CGFloat in [0.25, 0.73, 0.99, 1, 0.3, 0] {
            let target = top + fraction * (bottom - top)
            editor.setContentOffset(.init(x: 0, y: target), animated: false)
            editor.layoutIfNeeded()
            editor.layoutManager.ensureLayout(forBoundingRect: editor.bounds, in: editor.textContainer)
            XCTAssertEqual(editor.contentSize.height, height, accuracy: 1)
            XCTAssertEqual(editor.contentOffset.y, target, accuracy: 1)
        }
    }

    func testFencesKeepTheirFontUntilParsingFinishes() async throws {
        for language in ["swift", "mermaid"] {
            let source = "## Note\n\n~~~\(language)\nflowchart LR\n A[Idea] --> B[Note]\n~~~\n\n## End\n"
            let editor = try await open(source)
            let buffer = try XCTUnwrap(tab.buffer)
            let caret = source.ns.range(of: "B[Note").end
            tab.select(.init(location: caret, length: 0), edit: true)
            let code: UIFont = try XCTUnwrap(
                editor.textStorage.attribute(.font, at: editor.selectedRange.location - 1, effectiveRange: nil)
                    as? UIFont)
            XCTAssertTrue(code.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
            for character in ["s", "!", "!"] {
                XCTAssertEqual(editor.typingAttributes[.font] as? UIFont, code)
                editor.insertText(character)
                let last = editor.selectedRange.location - 1
                XCTAssertEqual(editor.textStorage.attribute(.font, at: last, effectiveRange: nil) as? UIFont, code)
            }
            _ = try await ready { buffer.parsed == buffer.revision ? true : nil }
            XCTAssertTrue(buffer.source.contains("B[Notes!!]"))
            XCTAssertEqual(editor.typingAttributes[.font] as? UIFont, code)
            tab.select(.init(location: 0, length: 0), edit: true)
            XCTAssertNotEqual(editor.typingAttributes[.font] as? UIFont, code)
        }
    }
}
