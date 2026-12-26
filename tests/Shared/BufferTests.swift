import Foundation
import Testing
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

@Suite("Source editing")
struct BufferTests {
    @Test func filenameAndInitialHeading() throws {
        let rename = FileRename(Entry(path: "Notes/Untitled-3.MD"), to: "API-notes_v2")
        #expect(rename.name == "API-notes_v2.MD")
        #expect(rename.title == "API Notes V2")
        let header = "---\ntags: [a]\n---\n"
        for (source, expected) in [
            ("# ", "# API Notes V2"), ("# \nBody\n", "# API Notes V2\nBody\n"),
            ("", "# API Notes V2\n\n"), (header + "Body", header + "# API Notes V2\n\nBody"),
        ] {
            let patch = try #require(try rename.initialHeading(in: source))
            #expect(source.replacing(patch.range, with: patch.text) == expected)
        }
        #expect(try rename.initialHeading(in: "# Existing\n") == nil)
        #expect(try rename.initialHeading(in: "Body\n\n# Existing\n") == nil)
        #expect(FileRename(Entry(path: "Draft.md"), to: "New").title == nil)
        #expect(FileRename(Entry(path: "Untitled.md"), to: "Untitled-2").title == nil)
        #expect(FileRename(Entry(path: "Untitled.md"), to: "Notes.txt").title == nil)
        #expect(FileRename(Entry(path: "A.txt"), to: "B").name == "B.txt")
        let folder = FileRename(Entry(path: "One.md", directory: true), to: "Two")
        #expect(folder.name == "Two")
        #expect(folder.title == nil)
    }

    @Test func formatAndContinue() throws {
        let buffer = NoteBuffer("- [x] 💎", markdown: true)
        buffer.sourceSelection = buffer.source.ns.range(of: "💎")
        #expect(buffer.surroundSelection(with: "**"))
        #expect(buffer.source == "- [x] **💎**")
        buffer.sourceSelection = NSRange(location: buffer.source.units, length: 0)
        #expect(buffer.continueLine())
        #expect(buffer.source.hasSuffix("\n- [ ] "))
        #expect(buffer.indentList(outdent: false))
        #expect(buffer.source.hasSuffix("\n\t- [ ] "))
        #expect(buffer.indentList(outdent: true))
        let check = try #require(buffer.model.spans.first { $0.kind == "task" })
        buffer.toggleTask(check.range)
        #expect(buffer.source.hasPrefix("- [ ] "))
        for _ in 0..<5 { buffer.undo() }
        #expect(buffer.source == "- [x] 💎")
        #expect(!buffer.canUndo)
        buffer.redo()
        #expect(buffer.source.slice(buffer.sourceSelection) == "💎")
        buffer.textColor("#abcdef")
        #expect(!buffer.canRedo)
        #expect(buffer.source.contains("color:#abcdef"))
    }

    @Test func typingAndStaleParses() throws {
        let buffer = NoteBuffer("", markdown: true)
        for key in ["💎", "e", "l", "l", "o"] { buffer.type(buffer.sourceSelection, text: key) }
        #expect(!buffer.install(try Markdown.parse("old"), revision: 2))
        #expect(buffer.parsed != buffer.revision)
        buffer.undo()
        #expect(buffer.source.isEmpty)
        buffer.redo()
        #expect(buffer.source == "💎ello")
        #expect(buffer.positions.position(buffer.sourceSelection.location).column == 7)
    }

    @Test func undoTypedReplacement() {
        let buffer = NoteBuffer("**text**", markdown: true)
        buffer.sourceSelection = NSRange(location: 2, length: 4)
        for letter in "Reflection" { buffer.type(buffer.sourceSelection, text: String(letter)) }
        #expect(buffer.source == "**Reflection**")
        buffer.undo()
        #expect(buffer.source == "**text**")
        buffer.redo()
        #expect(buffer.source == "**Reflection**")
    }

    @Test(arguments: [true, false])
    func answerWidthChangesWithInput(parseBetweenEdits: Bool) {
        let buffer = NoteBuffer("x*2=\nx = 4", markdown: true)
        buffer.sourceSelection = NSRange(location: 4, length: 0)
        #expect(buffer.answer == "8")
        #expect(buffer.acceptAnswer())
        let initial = buffer.source
        #expect(initial == "x*2=8<!--calc-->\nx = 4")
        buffer.type(buffer.source.ns.range(of: "4"), text: "12")
        if parseBetweenEdits { buffer.finishParsing() }
        buffer.type(buffer.source.ns.range(of: "12"), text: "101")
        buffer.finishParsing()
        #expect(buffer.source == "x*2=202<!--calc-->\nx = 101")
        buffer.undo()
        #expect(buffer.source == "x*2=24<!--calc-->\nx = 12")
        buffer.undo()
        #expect(buffer.source == initial)
        buffer.redo()
        buffer.redo()
        #expect(buffer.source == "x*2=202<!--calc-->\nx = 101")
    }

    @Test func viewportTracksBlocksBetweenParses() throws {
        let input = "# Test\n\n![[A.jpg]]\n\n**Details**\n\n![[B.jpg]]\n"
        var view = Projection(source: input, model: try Markdown.parse(input), live: true, active: nil, folded: [])
        let first = try #require(view.changes.first { $0.block?.target == "A.jpg" })
        let replacement = "💎 new text\n"
        let raw = NSRange(location: first.raw.location, length: 0)
        let visible = NSRange(location: first.visible.location, length: 0)
        view.apply(raw: raw, shown: visible, text: replacement)
        let source = input.replacing(raw, with: replacement)
        let next = try #require(view.changes.first { $0.block?.target == "B.jpg" })
        let visibleChanges = view.substitutions(in: next.visible)
        #expect(visibleChanges.count == 1)
        let block = try #require(visibleChanges.first?.block)
        #expect(block.range == next.raw)
        #expect(source.slice(block.range).trimmed == "![[B.jpg]]")
        #expect(view.substitutions(in: visible).isEmpty)
    }

    @Test func simultaneousCorrectionsPreserveHiddenMarkup() throws {
        let input = "Two **strong** words and [[Refraction|light]]"
        let buffer = NoteBuffer(input, markdown: true)
        var view = Projection(source: input, model: buffer.model, live: true, active: nil, folded: [])
        let patches = [
            TextPatch(view.display.ns.range(of: "Two"), "New"),
            TextPatch(view.display.ns.range(of: "light"), "rays"),
        ]
        let result = "New strong words and rays"
        let mapped = TextPatch.reconcile(patches, result: result, in: &view)
        #expect(mapped.count == 2)
        #expect(view.display == result)
        buffer.type(mapped, selection: view.rawRange(NSRange(location: result.units, length: 0)))
        #expect(buffer.source == "New **strong** words and [[Refraction|rays]]")
        #expect(buffer.undoDepth == 1)
        buffer.undo()
        #expect(buffer.source == input)
        buffer.redo()
        #expect(buffer.source == "New **strong** words and [[Refraction|rays]]")
    }

    @Test func inputFallbackKeepsCompleteEmoji() {
        var view = Projection(source: "a😃a", model: Markdown(), live: false, active: nil, folded: [])
        let changes = TextPatch.reconcile([], result: "a😇a", in: &view)
        #expect(changes.first?.range == NSRange(location: 1, length: 2))
        #expect(changes.first?.text == "😇")
        #expect(view.display == "a😇a")
        #expect(TextPatch.reconcile([], result: "a😇a", in: &view).isEmpty)
    }

    @Test(arguments: [true, false])
    func headingAttributeRangesStayOutOfTheUndoHistory(useRequested: Bool) {
        let original = "# **text**"
        let buffer = NoteBuffer(original, markdown: true)
        buffer.sourceSelection = NSRange(location: 4, length: 4)
        var view = Projection(
            source: original, model: buffer.model, live: true, active: original.line(at: 0), folded: [])
        var word = ""
        for letter in "Blue" {
            let selection = buffer.sourceSelection
            let extra = NSRange(location: selection.location, length: selection.length + 2)
            word.append(letter)
            let request = useRequested ? TextPatch(selection, String(letter)) : nil
            let mapped = TextPatch.reconcile(
                [TextPatch(extra, String(letter) + "**")],
                result: "# **" + word + "**", requested: request, in: &view)
            buffer.type(mapped, selection: NSRange(location: selection.location + 1, length: 0))
        }
        #expect(buffer.source == "# **Blue**")
        #expect(buffer.undoDepth == 1)
        buffer.undo()
        #expect(buffer.source == original)
        buffer.redo()
        #expect(buffer.source == "# **Blue**")
    }
}
