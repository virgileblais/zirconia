import Foundation
import SQLite3
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

@main struct CoreChecks {
    static func main() {
        do { try run() } catch {
            print("Core check failed: \(error.localizedDescription)")
            exit(1)
        }
    }
    private static func testPropertyEditing() throws {
        let header = "---\ntitle: 'Marie''s 🌻'  # name\nempty:\ntags: [a, b]\nowner:\n  name: Zoë\n---\n"
        for separator in ["\n", "\r\n"] {
            let source = header.replacingOccurrences(of: "\n", with: separator)
            let fields = try Markdown.parse(source).fields
            for (index, key, input, old, new) in [
                (0, false, "Sam's ❤️", "'Marie''s 🌻'", "'Sam''s ❤️'"),
                (1, false, "Filled", "empty:", "empty: Filled"), (2, false, "[a, c]", "[a, b]", "[a, c]"),
                (3, false, "\n  name: Anne\n  age: 9", "  name: Zoë", "  name: Anne\(separator)  age: 9"),
                (3, true, "author", "owner:", "author:"),
            ] {
                let edit = FrontmatterEdit(header: source, field: fields[index], key: key)
                let unchanged = try edit.patch(edit.text)
                precondition(unchanged == nil)
                let patch = try edit.patch(input)!
                precondition(
                    source.replacing(patch.range, with: patch.text) == source.replacingOccurrences(of: old, with: new))
            }
            for (key, input) in [(true, "owner"), (true, ""), (false, "Bad\n---\nBody"), (false, "A\nprop: X")] {
                let edit = FrontmatterEdit(header: source, field: fields[1], key: key)
                do {
                    _ = try edit.patch(input)
                    preconditionFailure("A field edit escaped its property")
                } catch is AppError {}
            }
        }
    }

    private static func testListPaste() {
        for (before, inserted, expected) in [
            ("-", "- some item", "- some item"),
            ("- ", "- [x] Done", "- [x] Done"),
            ("- Parent\n\t- ", "- A\n  - B\n- C", "- Parent\n\t- A\n\t  - B\n\t- C"),
            ("1. ", "1. One\n2. Two", "1. One\n2. Two"),
            ("- [ ] ", "- [x] Checked", "- [x] Checked"),
        ] {
            let buffer = NoteBuffer(before, markdown: true)
            buffer.sourceSelection = NSRange(location: before.units, length: 0)
            precondition(buffer.pasteListItem(inserted, replacing: buffer.sourceSelection))
            precondition(buffer.source == expected, buffer.source)
            buffer.undo()
            precondition(buffer.source == before)
        }
        for before in ["- Existing", "word-", "~~~sh\n- ", "---"] {
            let buffer = NoteBuffer(before, markdown: true)
            precondition(!buffer.pasteListItem("- A", replacing: .init(location: before.units, length: 0)))
        }
    }

    private static func testListFormatting() {
        let plain = "- First\n  - [ ] Green 🟢\n1. Third\n\n+ Last  \n"
        let styles: [(String, String, String, (NoteBuffer) -> Void)] = [
            ("bold", "**", "**", { $0.wrap("**") }),
            ("italic", "*", "*", { $0.wrap("*") }),
            ("strike", "~~", "~~", { $0.wrap("~~") }),
            ("underline", "<u>", "</u>", { $0.wrap("<u>", "</u>") }),
            ("highlight", "==blue:", "==", { $0.highlight("blue") }),
            ("textColor", "<span style=\"color:#ff1234\">", "</span>", { $0.textColor("#ff1234") }),
            ("font", "<span style=\"font-family:Menlo\">", "</span>", { $0.fontFace("Menlo") }),
        ]
        for (kind, opening, closing, apply) in styles {
            let note = NoteBuffer(plain, markdown: true)
            note.sourceSelection = NSRange(location: 0, length: plain.units)
            apply(note)
            let marked = ["First", "Green 🟢", "Third", "Last"].reduce(plain) {
                $0.replacingOccurrences(of: $1, with: opening + $1 + closing)
            }
            precondition(note.source == marked && note.undoDepth == 1, note.source)
            apply(note)
            precondition(note.source == plain, note.source)
            note.undo()
            precondition(note.source == marked)
            note.undo()
            precondition(note.source == plain)

            // Reuse the selection left by the first action. Its two outer
            // delimiters are hidden in Live view, but still part of the item.
            for (other, _, _, combine) in styles where kind != other {
                let list = NoteBuffer("- One two\n- Three\n- Four five", markdown: true)
                list.sourceSelection = NSRange(location: 0, length: list.source.units)
                apply(list)
                let first = list.source
                for partial in [false, true] {
                    if partial {
                        list.sourceSelection = NSUnionRange(first.ns.range(of: "two"), first.ns.range(of: "Four"))
                    }
                    combine(list)
                    let model = list.commandModel
                    let view = Projection(source: list.source, model: model, live: true, active: nil, folded: [])
                    precondition(view.display == "• One two\n• Three\n• Four five", list.source)
                    for name in [kind, other] {
                        precondition(model.spans.filter { $0.kind == name }.count == 3, list.source)
                    }
                    let start = list.source.ns.range(of: "One").location
                    let end = list.source.ns.range(of: "five").location
                    for offset in [start, end] {
                        precondition(model.spans.contains { $0.kind == other && $0.range.includes(offset) } == !partial)
                    }
                    combine(list)
                    precondition(list.source == first, list.source)
                }
            }
        }
        let crossing = "- **One two** plain\n- plain **Three four**"
        let selection = NoteBuffer(crossing, markdown: true)
        selection.sourceSelection = crossing.ns.range(of: "two** plain\n- plain **Three")
        selection.wrap("~~")
        precondition(
            selection.source == "- **One ~~two~~** ~~plain~~\n- ~~plain~~ **~~Three~~ four**", selection.source)
        selection.wrap("~~")
        precondition(selection.source == crossing)
        let partial = NoteBuffer("- First word\n- Last word", markdown: true)
        partial.sourceSelection = partial.source.ns.range(of: "word\n- Last")
        partial.wrap("**")
        precondition(partial.source == "- First **word**\n- **Last** word")
        partial.wrap("**")
        precondition(partial.source == "- First word\n- Last word")
        let words = NoteBuffer("- **One two**\n- **Three four**", markdown: true)
        words.sourceSelection = words.source.ns.range(of: "two**\n- **Three")
        words.wrap("**")
        precondition(words.source == "- **One** two\n- Three **four**", words.source)
        precondition(words.source.slice(words.sourceSelection) == "two\n- Three")
        words.undo()
        precondition(words.source == "- **One two**\n- **Three four**")
        let split = NoteBuffer("- **One two**\n- Three", markdown: true)
        split.sourceSelection = split.source.ns.range(of: "ne two**\n- Three")
        split.wrap("**")
        precondition(split.source == "- **One two**\n- **Three**", split.source)
        let mixed = NoteBuffer("- **A**\n- B", markdown: true)
        mixed.sourceSelection = NSRange(location: 0, length: mixed.source.units)
        mixed.wrap("**")
        precondition(mixed.source == "- **A**\n- **B**")
        mixed.wrap("**")
        precondition(mixed.source == "- A\n- B")
        precondition(mixed.surroundSelection(with: "*") && mixed.surroundSelection(with: "*"))
        precondition(mixed.source == "- **A**\n- **B**")
        for (source, expected) in [
            ("- __A__\n- **B**", "- A\n- B"),
            ("- **First** half\n- Second", "- **First half**\n- **Second**"),
            ("- First **half**\n- __Second__", "- **First half**\n- **Second**"),
            ("- **First** **half**\n- __Second__", "- First half\n- Second"),
            ("- ***One***\n- **_Two_**", "- *One*\n- _Two_"),
            ("- **First\n  continued**\n- **Next**", "- First\n  continued\n- Next"),
            ("- **First\n  continued**\n- Next", "- **First**\n  **continued**\n- **Next**"),
            ("- **A**\n\n~~~\n- example\n~~~\n\n- B", "- **A**\n\n~~~\n- example\n~~~\n\n- **B**"),
        ] {
            let note = NoteBuffer(source, markdown: true)
            note.sourceSelection = NSRange(location: 0, length: source.units)
            note.wrap("**")
            precondition(note.source == expected, note.source)
            note.undo()
            precondition(note.source == source)
        }
    }

    private static func testFormattingLayout() {
        let standard = FormattingTool.standard
        let wide = FormattingLayout(tools: standard)
        precondition(wide.slots.map(\.tool) == standard)
        precondition(standard == [.text, .font, .bold, .italic, .underline, .textColor, .highlight, .list])
        precondition(wide.overflow.contains(.mermaid) && wide.overflow.contains(.width))
        let first = wide.destination(at: CGPoint(x: 2, y: 10))
        let end = wide.destination(at: CGPoint(x: wide.width - 1, y: 12))
        let outside = wide.destination(at: CGPoint(x: 42, y: 80))
        precondition(wide.placing(.width, at: first) == [.width] + standard)
        precondition(wide.placing(.text, at: end) == standard.dropFirst() + [.text])
        precondition(wide.placing(.italic, at: outside) == standard.filter { $0 != .italic })
        let saved = wide.placing(.divider, at: first)
        precondition(FormattingTool.restore(saved.map(\.rawValue) + ["removed", "divider"]) == saved)
        precondition(FormattingTool.restore([]) == [] && FormattingTool.restore(nil) == standard)
        let prior: [FormattingTool] = [
            .text, .separator, .font, .bold, .italic, .textColor, .highlight, .strike, .code, .superscript,
            .subscriptText,
            .separator, .link, .quote, .list, .table, .mermaid, .attachment, .separator, .width,
        ]
        precondition(FormattingTool.restore(prior.map(\.rawValue), version: 2) == standard)
        let previous = prior.filter { $0 != .font && $0 != .textColor }
        let legacy = previous.filter { !$0.isLayoutItem && $0 != .mermaid }.map(\.rawValue)
        precondition(FormattingTool.restore(legacy, version: 0) == standard)
        precondition(FormattingTool.restore(previous.map(\.rawValue), version: 1) == standard)
        precondition(FormattingTool.restore(previous.map(\.rawValue)) == previous)
        precondition(FormattingTool.restore([], version: 0).isEmpty)
        precondition(FormattingTool.restore(["table", "spacer", "width"], version: 1) == [.table, .spacer, .width])
        let custom = FormattingTool.restore(["table", "spacer", "italic", "width", "highlight"], version: 1)
        precondition(custom == [.table, .spacer, .font, .italic, .width, .textColor, .highlight])
        let spaced: [FormattingTool] = [.bold, .spacer, .spacer, .italic, .separator, .width, .separator, .text]
        precondition(FormattingTool.restore(spaced.map(\.rawValue)) == spaced)
        let repeated = FormattingLayout(tools: spaced)
        precondition(
            repeated.placing(.spacer, moving: 2, at: .remove) == [
                .bold, .spacer, .italic, .separator, .width, .separator, .text,
            ])
        precondition(
            repeated.placing(.separator, moving: 6, at: .insert(0)) == [
                .separator, .bold, .spacer, .spacer, .italic, .separator, .width, .text,
            ])
        precondition(repeated.placing(.separator, at: .insert(2)).filter { $0 == .separator }.count == 3)
        precondition(repeated.placing(.bold, at: .insert(6)).filter { $0 == .bold }.count == 1)
        precondition(repeated.placing(.spacer, at: .remove) == spaced)
        precondition(repeated.placing(.italic, moving: 2, at: .remove) == spaced)
        let hidden = FormattingLayout(tools: [], available: 65)
        precondition(hidden.slots.isEmpty && hidden.width <= 65)
        let compact = FormattingLayout(tools: standard, available: 176)
        precondition(compact.slots.map(\.tool) == [.text, .font, .highlight])
        let reordered = compact.placing(.list, at: .insert(1))
        precondition(reordered == [.text, .list] + standard.dropFirst().dropLast())
        let removed = FormattingLayout(tools: compact.placing(.font, at: .remove), available: 176)
        precondition(!removed.slots.contains { $0.tool == .font } && !removed.overflow.contains(.font))
        for available in 48...1000 {
            let layout = FormattingLayout(tools: standard, available: CGFloat(available))
            let all = layout.slots.map(\.tool).filter { !$0.isLayoutItem } + layout.overflow
            let visible = layout.slots.map(\.tool)
            if available >= 103 { precondition(visible.contains(.highlight)) }
            if CGFloat(available) >= wide.width { precondition(visible == standard) }
            precondition(layout.slots.map { standard[$0.index] } == visible)
            precondition(!layout.overflow.contains { $0.isLayoutItem })
            precondition(layout.slots.map(\.index) == layout.slots.map(\.index).sorted())
            precondition(layout.width <= CGFloat(available))
            let commands = FormattingTool.allCases.filter { !$0.isLayoutItem }
            precondition(Set(all) == Set(commands) && all.count == commands.count)
            precondition(layout.slots.allSatisfy { $0.frame.maxX <= layout.more.minX })
            for (index, slot) in layout.slots.enumerated() {
                precondition(layout.placing(slot.tool, moving: slot.index, at: .insert(index)) == standard)
                precondition(layout.placing(slot.tool, moving: slot.index, at: .insert(index + 1)) == standard)
                let moved = layout.placing(slot.tool, moving: slot.index, at: .insert(layout.slots.count))
                precondition(moved.filter { $0 != slot.tool } == standard.filter { $0 != slot.tool })
                if !slot.tool.isLayoutItem {
                    precondition(moved.filter { !$0.isLayoutItem && visible.contains($0) }.last == slot.tool)
                }
            }
        }
    }
    private static func testHistory() {
        typealias Visit = NavigationHistory.Visit
        let a = Visit(path: "A.md", selection: NSRange(location: 3, length: 7))
        let b = Visit(path: "Folder/B.md", selection: nil)
        let c = Visit(path: "C.md", selection: nil)
        let blank = Visit(path: "", selection: nil)
        let resolve: (String) -> URL? = { URL(fileURLWithPath: $0) }
        var history = NavigationHistory()
        history.record(leaving: a)
        history.record(leaving: b)
        precondition(history.move(back: true, leaving: c, resolve: resolve)?.0 == b)
        precondition(history.update(b) { $0.hasPrefix("Folder/") ? nil : $0 } == nil)
        precondition(history.canNavigate(back: true) && history.canNavigate(back: false))
        precondition(history.move(back: true, leaving: blank, resolve: resolve)?.0 == a)
        precondition(!history.canNavigate(back: true))
        precondition(history.move(back: false, leaving: a, resolve: resolve)?.0 == c)
        precondition(!history.canNavigate(back: false))
        precondition(history.update(c) { $0 == c.path ? nil : "renamed.md" } == nil)
        let restored = history.move(back: true, leaving: blank, resolve: resolve)?.0
        precondition(restored == Visit(path: "renamed.md", selection: a.selection))
        precondition(!history.canNavigate(back: false))
        history.record(leaving: a)
        history.record(leaving: b)
        let skipped = history.move(back: true, leaving: c) { $0 == b.path ? nil : resolve($0) }
        precondition(skipped?.0 == a)
        history.record(leaving: blank)
        precondition(!history.canNavigate(back: false) && !history.canNavigate(back: true))
    }

    private static func testFileSearch(_ vault: Vault) throws {
        let search = FileSearch()
        func waitForResults() throws {
            let deadline = Date().addingTimeInterval(4)
            while search.isPending && deadline.timeIntervalSinceNow > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            guard !search.isPending else { throw AppError("Search did not finish") }
        }
        var accepted = [String]()
        search.onReturn = { [weak search] in accepted.append(search?.matches.first?.path ?? "") }
        search.search("waves", vault: vault)
        try waitForResults()
        precondition(search.matches.map(\.path) == ["Test.md"])
        search.search("no_such_match", vault: vault)
        precondition(search.matches.isEmpty)
        try waitForResults()
        precondition(search.matches.isEmpty && search.message == "No matches")
        search.search("after:99-99-0000", vault: vault)
        try waitForResults()
        precondition(search.matches.isEmpty && !search.message.isEmpty && search.message != "No matches")
        search.search("waves", vault: vault)
        search.accept()
        search.search("testencoding3", vault: vault)
        search.accept()
        for _ in 0..<50 { search.refresh() }
        try waitForResults()
        precondition(accepted == ["50% [A|B] #2 💎.md"] && search.message.isEmpty)
        search.discard()
        precondition(search.matches.isEmpty && search.query == nil)
        search.search("waves", vault: vault)
        search.discard()
        search.search("Test", vault: vault, scope: .names)
        try waitForResults()
        precondition(search.matches.map(\.path) == ["Test.md"] && accepted.count == 1)
    }

    private static func testSearchDuringScan(in folder: URL) throws {
        func wait(_ description: String, until ready: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(2)
            while !ready() && deadline.timeIntervalSinceNow > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            if !ready() { throw AppError("Timed out waiting for " + description) }
        }
        let root = folder.appendingPathComponent("Search")
        let cache = folder.appendingPathComponent("Cache")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("lagoon".utf8).write(to: root.appendingPathComponent("Island.md"))
        let vault = try Vault(root: root, cache: cache)
        // Hold the writer before its first commit, keeping the read snapshot empty.
        var db: OpaquePointer?
        let file = cache.appendingPathComponent("v1-\(vault.id).sqlite")
        precondition(sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        vault.indexing.async { _ = try? vault.scan() }
        try wait("the first scan") { (try? vault.status().busy) == true }

        // A slow earlier reader must not block the current search.
        let release = DispatchSemaphore(value: 0)
        vault.searching.addOperation { release.wait() }
        defer { release.signal() }
        let search = FileSearch()
        search.search("la", vault: vault)
        precondition(search.message == "Searching…")
        try wait("the initial query") { !search.isPending }
        precondition(search.matches.isEmpty && search.message == "Indexing…")
        precondition(sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        try wait("the same query to find the newly indexed file") { !search.matches.isEmpty }
        precondition(search.matches.map(\.path) == ["Island.md"] && search.message.isEmpty)
    }

    private static func run() throws {
        testHistory()
        try TextKitChecks.run()
        testListPaste()
        try testPropertyEditing()
        testListFormatting()
        testFormattingLayout()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ZirconiaCheck-\(UUID().uuidString)")
        let folder = path.appendingPathComponent("Workspace")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        try testSearchDuringScan(in: path)
        let original =
            "---\ntags: [art]\n---\n# 💎 Test\n\nSee [[One#Two|notes]] and ==blue:waves==.\n\n## More\n\n- [x] Hello\n![[test.mp3#t=31,47|420]]\n"
        var positions = LineIndex("One\nTwo💎\nThree")
        positions.replace(NSRange(location: 3, length: 1), with: " 👋\n\n")
        precondition(positions.position(8) == (3, 1))
        positions.replace(NSRange(location: 0, length: 8), with: "")
        precondition(positions.position(6) == (2, 1))
        let metadata = "---\ntags:\n  - One\n  - Two\nparent:\n  child: text\n---\n# Title"
        let properties = try Markdown.parse(metadata).fields
        precondition(properties.count == 2 && properties.allSatisfy(\.complex))
        precondition(metadata.slice(properties[1].range) == "parent:\n  child: text")
        let d = try Markdown.parse(original)
        precondition(Markdown.filename(for: "Foo Bar", extension: "md") == "foo-bar.md")
        precondition(Markdown.filename(for: "  CAFE\u{301} / 東京_2026.MDX  ", extension: "MDX") == "café-東京-2026.MDX")
        precondition(Markdown.filename(for: "../a :: b---c", extension: "md") == "a-b-c.md")
        precondition(Markdown.filename(for: "  ///...  ", extension: "md") == nil)
        precondition(Markdown.applyingPrefix("- ", to: "  - [x] Done") == "  - Done")
        precondition(Markdown.applyingPrefix("- [ ] ", to: "- [x] One\n2. Two") == "- [x] One\n- [ ] Two")
        precondition(Markdown.applyingPrefix("1. ", to: "One\nTwo\n") == "1. One\n2. Two\n")
        precondition(Markdown.applyingPrefix("1. ", to: "3. One\n4. Two") == "One\nTwo")
        precondition(Markdown.applyingPrefix("> ", to: "## Title") == "> Title")
        precondition(Markdown.applyingPrefix("", to: "> Text\n# Heading") == "Text\nHeading")
        precondition(Markdown.applyingPrefix("- ", to: "") == "- ")
        let rendered = Projection(source: original, model: d, live: true, active: nil, folded: [])
        precondition(rendered.display.hasPrefix("💎 Test\n\nSee notes and waves."), rendered.display)
        for word in ["💎", "Test", "notes", "waves", "Hello"] {
            let raw = original.ns.range(of: word)
            let visible = rendered.display.ns.range(of: word)
            precondition(raw.location != NSNotFound && visible.location != NSNotFound)
            precondition(rendered.visibleRange(raw) == visible)
            precondition(rendered.rawRange(visible) == raw, "\(rendered.rawRange(visible)) vs \(raw)")
        }
        let all = NSRange(location: 0, length: rendered.display.units)
        precondition(rendered.editingRange(all) == NSRange(location: 0, length: original.units))
        let wrapped = "---\nstatus: Draft\n---\n**Only**"
        let strong = Projection(
            source: wrapped, model: try Markdown.parse(wrapped), live: true, active: nil, folded: [])
        precondition(strong.display == "Only")
        precondition(
            strong.editingRange(NSRange(location: 0, length: 4)) == NSRange(location: 0, length: wrapped.units))
        precondition(wrapped.slice(strong.rawRange(NSRange(location: 0, length: 4))) == "Only")
        for wrapper in [
            "**_word_**", "_word_", "~~word~~", "==green:word==", "[word](file.md)", "[[File|word]]",
            "### word ###", "word\n====", "[**word**](notes.md)", "**==green:word==**",
            "^word^", "~word~", "`word`", "### word", "> word", "```text\nword\n```", "==pink:word\nword==",
        ] {
            let input = "Other\n\n" + wrapper + "\n\nAfter"
            let model = try Markdown.parse(input)
            let body = input.ns.range(of: wrapper.contains("word\nword") ? "word\nword" : "word")
            precondition(input.slice(model.includingFormatting(body)) == wrapper, wrapper)
            let partial = input.ns.range(of: "ord")
            precondition(model.includingFormatting(partial) == partial)
        }
        let active = Projection(
            source: original, model: d, live: true, active: original.line(at: d.links[0].start), folded: [])
        precondition(active.display.contains("[[One#Two|notes]]"))
        let folded = Projection(source: original, model: d, live: true, active: nil, folded: [d.headings[1].start])
        precondition(!folded.display.contains("Hello"))
        let attachment = rendered.changes.first { $0.block != nil && $0.text == "\u{fffc}" }!.visible
        precondition(original.slice(rendered.rawRange(attachment)) == "![[test.mp3#t=31,47|420]]")
        var edited = rendered
        let r = original.ns.range(of: "Test")
        edited.apply(raw: r, shown: rendered.visibleRange(r), text: "Testing 🥳")
        let revised = original.replacing(r, with: "Testing 🥳")
        precondition(edited.rawRange(edited.display.ns.range(of: "waves")) == revised.ns.range(of: "waves"))
        precondition(MediaTarget("notes.m4a#t=1:03,1:30").stop == 90)
        precondition(NoteAnchor("More").locate(in: original, model: d)?.location == d.headings[1].start)
        if case .grid(2, 4, 26) = NoteAnchor("table=2&cell=AA5") {} else { fatalError("grid reference") }
        if case .grid(1, 2, nil) = NoteAnchor("row=3") {} else { fatalError("row reference") }
        if case .grid(1, nil, 27) = NoteAnchor("col=AB") {} else { fatalError("column reference") }
        if case .heading("CO2") = NoteAnchor("heading=CO2") {} else { fatalError("explicit heading") }
        precondition(NoteAnchor("text=one").locate(in: original, model: d) == original.ns.range(of: "One"))
        let lines = "A bright prism\n✨ A bright prism\nFirst draft ^b9ce5bd8\n[[Draft#^b9ce5bd8]]"
        let anchored = try Markdown.parse(lines)
        let offset = lines.ns.range(of: "✨").location
        let link = NoteAnchor.blockLink(path: "Draft.md", source: lines, at: offset, model: anchored)
        precondition(link == "[[/Draft.md#block=a-bright-prism&occurrence=2|A bright prism]]")
        let styled = "==blue:First== reading\n<span style=\"color:#FA7882\">First</span> [[project.md|reading]]\n"
        let styledModel = try Markdown.parse(styled)
        let second = styled.ns.range(of: "<span").location
        let clean = NoteAnchor.blockLink(path: "Lab.md", source: styled, at: second, model: styledModel)
        precondition(clean == "[[/Lab.md#block=first-reading&occurrence=2|First reading]]", clean)
        let changed = styled.replacingOccurrences(of: "#FA7882", with: "#3456A9")
        let changedModel = try Markdown.parse(changed)
        precondition(
            NoteAnchor("block=first-reading&occurrence=2").locate(in: changed, model: changedModel)?.location == second)
        let fragment = MediaTarget(try Markdown.parse(link).links[0].target).fragment
        precondition(NoteAnchor(fragment).locate(in: lines, model: anchored) == lines.line(at: offset))
        precondition(NoteAnchor("^b9ce5bd8").locate(in: lines, model: anchored) != nil)
        precondition(
            !Projection(source: lines, model: anchored, live: true, active: nil, folded: []).display.contains(
                "b9ce5bd8"))
        precondition(Projection(source: lines, model: anchored, live: false, active: nil, folded: []).display == lines)
        let sheet = try Sheet.read("| Rate | Days | Cost |\n|---|---|---|\n| 50 | 2 | =A1*B1 |")
        precondition(sheet.values[0][2] == "100")
        for source in 1...3 {
            precondition(sheet.allowsColumnDrag(from: source, to: -1))
            for target in 1...3 { precondition(sheet.allowsColumnDrag(from: source, to: target)) }
            for target in [-2, 0, 4] { precondition(!sheet.allowsColumnDrag(from: source, to: target)) }
        }
        for source in [-1, 0, 4] {
            precondition(!sheet.allowsColumnDrag(from: source, to: -1))
            precondition(!sheet.allowsColumnDrag(from: source, to: 2))
        }
        let appended = try sheet.advance(.tab, row: 0, col: 2)
        precondition(appended.row == 0 && appended.col == 3 && appended.sheet.rows.count == 1)
        let previous = try appended.sheet.advance(.backtab, row: 0, col: 3, value: "8")
        precondition(previous.row == 0 && previous.col == 2 && previous.sheet.rows[0][3] == "8")
        let extra = try sheet.advance(.enter, row: 0, col: 1)
        let entered = try extra.sheet.edit("set", row: 1, col: 0, value: "8")
        let inserted = try entered.advance(.enter, row: 0, col: 1, value: "3")
        precondition(inserted.row == 1 && inserted.col == 1 && inserted.sheet.rows[1] == ["", "", ""])
        precondition(inserted.sheet.values[0][2] == "150" && inserted.sheet.rows[2][0] == "8")
        precondition(inserted.sheet.rowDestination(from: 0, above: 3) == 2)
        precondition(inserted.sheet.rowDestination(from: 2, above: 0) == 0)
        for gap in [-1, 1, 2, 4] { precondition(inserted.sheet.rowDestination(from: 1, above: gap) == nil) }
        let moved = try inserted.sheet.edit("moveRow", row: 0, col: 0, target: 2)
        precondition(moved.rows.last == ["50", "3", "=A3*B3"])
        let reordered = try moved.edit("moveColumn", row: 0, col: 0, target: 2)
        precondition(reordered.headers == ["Days", "Cost", "Rate"] && reordered.values[2] == ["3", "150", "50"])
        let nextColumn = try inserted.sheet.advance(.tab, row: 0, col: 2)
        precondition(nextColumn.row == 0 && nextColumn.col == 3 && nextColumn.sheet.rows.allSatisfy { $0.count == 4 })
        let empty = try Sheet.read("| Value |\n| --- |")
        let added = try empty.advance(.enter, row: 0, col: 0)
        precondition(added.sheet.rows == [[""]] && added.row == 0)
        let file = folder.appendingPathComponent("Test.md")
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data(original.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        try bytes.write(to: file)
        let open = try OpenFile(url: file)
        precondition(open.decoded.content == original)
        try open.save(original + "Next\n")
        let saved = try Data(contentsOf: file)
        precondition(saved == bytes + Data("Next\r\n".utf8))
        try Data("changed elsewhere".utf8).write(to: file)
        do {
            try open.save(original)
            fatalError("Did not catch a conflict")
        } catch StorageIssue.conflict {}
        try open.save(original, overwrite: true)
        let v = try Vault(root: folder, cache: path.appendingPathComponent("Cache"))
        do {
            _ = try AttachmentStore.store(.image(Data("Not a picture".utf8)), into: v)
            fatalError("Accepted non-image clipboard bytes")
        } catch is AppError {}
        precondition(!FileManager.default.fileExists(atPath: v.url("Attachments").path))
        let external = path.appendingPathComponent("Image.bin")
        let imported = Data([0, 1, 2, 3])
        try imported.write(to: external)
        for expected in ["Attachments/Image.bin", "Attachments/Image 2.bin"] {
            let stored = try AttachmentStore.store(.file(external), into: v)
            precondition(stored == expected && (try? Data(contentsOf: v.url(stored))) == imported)
        }
        try FileManager.default.removeItem(at: v.url("Attachments"))
        let scan = try v.scan()
        precondition(scan.total == 1)
        let found = try v.search("waves")
        precondition(found.first?.path == "Test.md")
        let urls = try Markdown.parse("[Wikipedia](wikipedia.com) [[wikipedia.com/wiki/Color#Blue]]")
        let opened = urls.links.compactMap { v.destination($0.target, from: "Test.md").url?.absoluteString }
        precondition(opened == ["https://wikipedia.com", "https://wikipedia.com/wiki/Color#Blue"])
        precondition(MediaTarget.externalURL("en.wikipedia.org:8443/a?q=b#more")?.port == 8443)
        precondition(MediaTarget.externalURL("http://localhost:8000")?.scheme == "http")
        precondition(MediaTarget.externalURL("mailto:editor@example.org")?.scheme == "mailto")
        for local in ["#heading", "../Notes.md", "a.png", "foo.pdf", "file:///etc", "javascript:alert(1)", "a..org"] {
            precondition(MediaTarget.externalURL(local) == nil, local)
        }
        try Data().write(to: v.url("wikipedia.com.md"))
        let collision = v.destination("wikipedia.com", from: "Test.md")
        precondition(collision.path == "wikipedia.com.md" && collision.url == nil)
        try FileManager.default.removeItem(at: v.url("wikipedia.com.md"))
        let odd = "50% [A|B] #2 💎.md"
        let url = folder.appendingPathComponent(odd)
        let noteLink = "[[/\(odd.wikiComponent)#text=A%20B|odd]]"
        let note = try Markdown.parse(noteLink)
        precondition(note.links.count == 1 && MediaTarget(note.links[0].target).fragment == "text=A B")
        let encodings: [(String.Encoding, Data)] = [
            (.utf16LittleEndian, Data([0xff, 0xfe])), (.utf16BigEndian, Data([0xfe, 0xff])),
            (.utf32LittleEndian, Data([0xff, 0xfe, 0, 0])), (.utf32BigEndian, Data([0, 0, 0xfe, 0xff])),
        ]
        for (i, entry) in encodings.enumerated() {
            let body = "café 💎 testencoding\(i)\r\n"
            let bytes = entry.1 + body.data(using: entry.0)!
            let decoded = try FileText(data: bytes)
            precondition(decoded.content == "café 💎 testencoding\(i)\n")
            let roundtrip = try decoded.data(decoded.content)
            precondition(roundtrip == bytes)
            try bytes.write(to: url)
            try v.refresh([odd])
            let indexed = try v.search("testencoding\(i)")
            precondition(indexed.first?.path == odd, "Unicode index \(i)")
        }
        try testFileSearch(v)
        precondition(v.resolve(note.links[0].target, from: "Test.md") == odd, "Escaped Markdown destination")
        let script = folder.appendingPathComponent("script.py")
        try Data("#!/usr/bin/env python3\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o751], ofItemAtPath: script.path)
        let executable = try OpenFile(url: script)
        try executable.save("#!/usr/bin/env python3\nprint('é')\n")
        let attributes = try FileManager.default.attributesOfItem(atPath: script.path)
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue
        guard mode == 0o751 else { throw AppError("Executable permissions changed on save to \(mode ?? -1)") }
        let canonical = "#!/usr/bin/env python3\nprint('e\u{301}')\n"
        try executable.save(canonical)
        let onDisk = try Data(contentsOf: script)
        guard onDisk == Data(canonical.utf8) else { throw AppError("Dropped a change in Unicode composition") }
        try FileManager.default.removeItem(at: script)
        do {
            try executable.save("revision")
            throw AppError("Recreated a deleted file without consent")
        } catch StorageIssue.missing {}
        let lowercase = v.url("naming test.md")
        let uppercase = v.url("Naming Test.md")
        try Data("hello".utf8).write(to: lowercase)
        try v.refresh(["naming test.md"])
        guard v.validDestination("Naming Test.md", from: "naming test.md") else {
            throw AppError("Case-only move rejected before coordination")
        }
        try coordinatedMove(from: lowercase, to: uppercase, matching: try OpenFile(url: lowercase))
        let items = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard items.contains("Naming Test.md"), !items.contains("naming test.md") else {
            throw AppError("Case-only move left the old name on disk")
        }
        try v.refresh(["naming test.md", "Naming Test.md"])
        let foundNames = try v.search("naming", scope: .names).map(\.path)
        guard foundNames == ["Naming Test.md"] else { throw AppError("Quick Open after changing case: \(foundNames)") }
        let confirm = Entry(path: "Naming Test.md")
        let target = FileTarget(confirm, in: v)
        precondition(target != nil && FileTarget(confirm, in: v) == target)
        precondition(FileTarget(Entry(path: "", directory: true), in: v) == nil)
        precondition(FileTarget(Entry(path: confirm.path, directory: true), in: v) == nil)
        try FileManager.default.moveItem(at: v.url(confirm.path), to: v.url("Moved.md"))
        precondition(FileTarget(confirm, in: v) == nil)
        try Data("Replacement".utf8).write(to: v.url(confirm.path))
        precondition(FileTarget(confirm, in: v) != target)
        try testFolderReplacement(v)
        print("Core checks passed: Rust bridge, live offsets, links, folds, tables, saves and conflicts")
    }

    private static func testFolderReplacement(_ folder: Vault) throws {
        let fm = FileManager.default
        let name = "Daily [2026], work"
        let scope = folder.url(name)
        try fm.createDirectory(at: scope, withIntermediateDirectories: true)
        let doc = scope.appendingPathComponent("Document.md")
        let stale = scope.appendingPathComponent("Stale.md")
        let outside = folder.url("Outside.md")
        let bytes = Data([0xff, 0xfe]) + "🌐 Match-07\r\nMatch-18\r\n".data(using: .utf16LittleEndian)!
        let changed = Data([0xff, 0xfe]) + "🌐 Sample-07\r\nSample-18\r\n".data(using: .utf16LittleEndian)!
        for url in [doc, stale, outside] { try bytes.write(to: url) }
        try Data("Match-08\r\nDifferent\n".utf8).write(to: scope.appendingPathComponent("Mixed.md"))
        let query = FolderQuery(
            search: TextQuery(pattern: #"Match-(\d+)"#, mode: .regex), replacement: "Sample-$1",
            include: FolderQuery.mask(for: name), exclude: "")
        func preview() throws -> FolderPreview { try query.preview(in: folder, progress: Progress()) }
        func write(_ plan: FolderPreview, undo: Bool = false, busy: Set<String> = []) -> FolderPreview {
            FolderPreview.write(plan.files, in: folder, undo: undo, busy: busy, progress: Progress())
        }
        func contents(_ url: URL) throws -> Data { try Data(contentsOf: url) }
        let plan = try preview()
        guard plan.files.map(\.count) == [2, 2], plan.issues.first?.contains("Mixed.md") == true,
            try contents(doc) == bytes
        else { throw AppError("Invalid folder preview") }
        try Data("Provider edit".utf8).write(to: stale)
        let completed = write(plan)
        guard completed.files.count == 1, completed.issues.count == 1,
            try contents(doc) == changed, try contents(stale) == Data("Provider edit".utf8),
            try contents(outside) == bytes
        else { throw AppError("Overwrote external changes or altered original encoding") }
        let reverted = write(completed, undo: true)
        guard reverted.issues.isEmpty, try contents(doc) == bytes else {
            throw AppError("Failed to undo a folder edit")
        }
        let second = try preview()
        let skipped = write(second, busy: Set(second.files.map(\.path)))
        guard skipped.files.isEmpty, skipped.issues.count == 1 else { throw AppError("Changed a busy document") }
        let applied = write(second)
        try Data("More changes".utf8).write(to: doc)
        let conflict = write(applied, undo: true)
        guard conflict.files.isEmpty, try contents(doc) == Data("More changes".utf8) else {
            throw AppError("Undo dropped an external edit")
        }
        try bytes.write(to: doc)
        let third = try preview()
        try fm.removeItem(at: doc)
        try fm.createSymbolicLink(at: doc, withDestinationURL: outside)
        let refusal = write(third)
        guard refusal.files.isEmpty, refusal.issues.count == 1, try contents(outside) == bytes else {
            throw AppError("Accepted a symlink swapped in after preview")
        }
    }
}
