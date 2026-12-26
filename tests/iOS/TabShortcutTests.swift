import UIKit
import XCTest

@testable import ZirconiaIOS

@MainActor
final class TabShortcutTests: XCTestCase {
    private func ready<T>(_ lookup: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if let match = lookup() { return match }
            try await Task.sleep(for: .milliseconds(30))
        }
        return try XCTUnwrap(lookup())
    }

    private func send(_ command: UIKeyCommand) throws {
        let action = try XCTUnwrap(command.action)
        XCTAssertTrue(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
    }

    private func notebook() async throws -> (CommandView, Workspace, NoteTab) {
        #if !targetEnvironment(simulator)
            throw XCTSkip("The disposable notebook is only available in Simulator.")
        #endif
        continueAfterFailure = false
        let identifier = try XCTUnwrap(ProcessInfo.processInfo.environment["ZIRCONIA_TEST_NOTEBOOK"])
        let commands: CommandView = try await ready {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .compactMap { CommandView.windows.object(forKey: $0) }.first
        }
        let workspace = try XCTUnwrap(commands.workspace)
        let tab = try await ready { workspace.booting ? nil : workspace.active }
        XCTAssertTrue(tab.book.local)
        XCTAssertEqual(tab.book.scope.url.deletingLastPathComponent().lastPathComponent, identifier)
        return (commands, workspace, tab)
    }

    func testBackToBackTabShortcutsInReader() async throws {
        let (commands, workspace, original) = try await notebook()
        let keys: [UIKeyCommand] = try await ready {
            guard commands.isFirstResponder else { return nil }
            return commands.window?.rootViewController?.keyCommands
        }
        let create = try XCTUnwrap(keys.first { $0.input == "t" && $0.modifierFlags == .command })
        let back = try XCTUnwrap(keys.first { $0.input == "[" && $0.modifierFlags == [.command, .shift] })
        let previous = try XCTUnwrap(workspace.tabs.last)
        let count = workspace.tabs.count
        try send(create)
        let blank = try XCTUnwrap(workspace.active)
        XCTAssertEqual(workspace.tabs.count, count + 1)
        XCTAssertTrue(workspace.tabs.last === blank)
        // A delayed key from the outgoing editor must not change the new tab.
        TabShortcut.previous.perform(in: workspace, from: original)
        XCTAssertTrue(workspace.active === blank)
        // Deliver the next key before SwiftUI can refresh the window's commands.
        try send(back)
        XCTAssertTrue(workspace.active === previous)
        await workspace.close(blank)
        workspace.activate(original)
        XCTAssertEqual(workspace.tabs.count, count)
    }

    func testOpenInNewTabWaitsForSaveAndRename() async throws {
        let (_, workspace, original) = try await notebook()
        workspace.newTab()
        let source = try XCTUnwrap(workspace.active)
        await workspace.createNote()
        let buffer = try XCTUnwrap(source.buffer)
        let untitled = source.path
        let heading = "Twin \(UUID().uuidString)"
        let text = "# \(heading)\n\nOriginal"
        buffer.replace(NSRange(location: 0, length: buffer.source.utf16.count), with: text)
        XCTAssertTrue(source.dirty)
        // Open the old path before autosave has run. The first read must see
        // the finished write at the new path, without waiting for a file event.
        workspace.open(.init(path: untitled), newTab: true)
        let reader: NoteTab = try await ready {
            guard let tab = workspace.active, tab !== source, tab.buffer != nil || tab.error != nil else { return nil }
            return tab
        }
        XCTAssertNil(reader.error)
        XCTAssertFalse(source.dirty)
        XCTAssertNotEqual(source.path, untitled)
        XCTAssertEqual(reader.path, source.path)
        XCTAssertEqual(reader.buffer?.source, text)
        await workspace.close(reader)
        await workspace.close(source)
        workspace.activate(original)
    }

    // Look up the commands that UIKit actually exposes on each responder.
    // Send actions without specifying a target so UIKit must route them.
    func testNewTabFromFirstResponder() async throws {
        let (commands, workspace, tab) = try await notebook()
        // A stopped test can leave the last selection on its blank tab.
        if tab.path.isEmpty { workspace.open(.init(path: Location.sample)) }
        let editor: WritingView = try await ready {
            guard let view = tab.editorView, view.window?.isKeyWindow == true else { return nil }
            return view
        }
        let before = try XCTUnwrap(tab.buffer?.source)
        XCTAssertFalse(before.isEmpty)
        XCTAssertTrue(editor.becomeFirstResponder())
        XCTAssertTrue(editor.isFirstResponder)
        editor.selectedRange = NSRange(location: editor.textStorage.length, length: 0)
        let draft = before + "Lapis test."
        editor.insertText("Lapis test.")
        XCTAssertEqual(tab.buffer?.source, draft)
        XCTAssertTrue(tab.dirty)
        let keys = try XCTUnwrap(editor.keyCommands)
        let underline = try XCTUnwrap(keys.first { $0.input == "u" && $0.modifierFlags == .command })
        editor.selectedRange = (editor.text as NSString).range(of: "Lapis test.", options: .backwards)
        try send(underline)
        XCTAssertEqual(tab.buffer?.source, before + "<u>Lapis test.</u>")
        try send(underline)
        XCTAssertEqual(tab.buffer?.source, draft)
        workspace.undo()
        workspace.undo()
        XCTAssertEqual(tab.buffer?.source, draft)
        let create = try XCTUnwrap(keys.first { $0.input == "t" && $0.modifierFlags == .command })
        XCTAssertTrue(create.wantsPriorityOverSystemBehavior)
        XCTAssertFalse(keys.contains { $0.input == "t" && $0.modifierFlags.isEmpty })
        let count = workspace.tabs.count
        try send(create)
        XCTAssertEqual(workspace.tabs.count, count + 1)
        let blank = try XCTUnwrap(workspace.active)
        XCTAssertTrue(blank.path.isEmpty)
        XCTAssertFalse(editor.isFirstResponder)
        let back: UIKeyCommand = try await ready {
            guard commands.isFirstResponder else { return nil }
            return commands.window?.rootViewController?.keyCommands?.first {
                $0.input == "[" && $0.modifierFlags == [.command, .shift]
            }
        }
        try send(back)
        XCTAssertTrue(workspace.active === tab)
        XCTAssertEqual(tab.buffer?.source, draft)
        // Restore the fixture and prove this is still the original undo stack.
        workspace.undo()
        XCTAssertEqual(tab.buffer?.source, before)
        let saved = await tab.save()
        XCTAssertTrue(saved)
        await workspace.close(blank)
        XCTAssertEqual(workspace.tabs.count, count)
    }
}
