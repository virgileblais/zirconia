import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import simd

/// Exercise AppKit without an application event loop or onscreen windows.
/// A hidden host provides a real field editor for native table tests.
@MainActor @main struct ViewChecks {
    static func main() throws {
        checkFocus()
        try testFrontmatter()
        testLiveListFormatting()
        if CommandLine.arguments.contains("--sidebar-only") {
            try testSearch(sidebarOnly: true)
            checkFocus()
            print("Sidebar, Quick Open and front matter checks passed without a window")
            return
        }
        try testToolbar()
        testLiveListPaste()
        try testPropertyInput()
        try testSearch()
        testImageFit()
        testCube()
        testInlineDiagrams()
        testMathInput()
        try testTableInput()
        try testTableSizing()
        try testTableInsideNote()
        testCaret()
        testStableScrolling()
        testHeadingTransitions()
        testHeadingDisclosure()
        testFencedTyping()
        testWorkspace()
        try FileTreeChecks().run()
        checkFocus()
        print("AppKit checks passed for the toolbar, search, caret, sidebar and notices")
    }

    private static func checkFocus() {
        precondition(!(NSApp?.isRunning ?? false))
        precondition(NSApp?.windows.allSatisfy { !$0.isVisible && !$0.isKeyWindow } ?? true)
    }

    private static func testLiveListPaste() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 700, height: 480))
        editor.load("- **some item**", path: "Copy.md", live: true)
        let text = editor.text
        precondition(text.string == "• some item")
        text.setSelectedRange(NSRange(location: 0, length: text.string.units))
        editor.transferSelection(to: board, cut: false)
        precondition(board.string(forType: .string) == "- **some item**")
        for live in [true, false] {
            for prefix in ["-", "- ", "- [ ] "] {
                let before = "- Existing\n" + prefix
                editor.load(before, path: "Destination.md", live: live)
                editor.focus(NSRange(location: before.units, length: 0))
                precondition(text.pasteText(from: board))
                precondition(editor.source == "- Existing\n- **some item**", editor.source)
                editor.undo.undo()
                precondition(editor.source == before)
            }
        }
        editor.load("Ordinary ", path: "Plain.md", live: true)
        editor.focus(NSRange(location: editor.source.units, length: 0))
        precondition(text.pasteText(from: board) && editor.source == "Ordinary - **some item**")
    }

    private static func testLiveListFormatting() {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 700, height: 480))
        let plain = "- First\n- Second\n- Third"
        editor.load(plain, path: "List.md", live: true)
        editor.text.setSelectedRange(NSRange(location: 0, length: editor.text.string.units))
        editor.wrap("~~")
        precondition(editor.source == "- ~~First~~\n- ~~Second~~\n- ~~Third~~")
        editor.focus(editor.sourceSelection, edit: false)
        let value = editor.text.attributedString()
        precondition(value.string == "• First\n• Second\n• Third", value.string)
        for bullet in ["• First", "• Second", "• Third"] {
            let start = value.string.ns.range(of: bullet).location
            precondition(value.attribute(.strikethroughStyle, at: start, effectiveRange: nil) == nil)
            precondition(value.attribute(.strikethroughStyle, at: start + 2, effectiveRange: nil) != nil)
        }
        editor.wrap("~~")
        precondition(editor.source == plain)
        editor.undo.undo()
        precondition(editor.source == "- ~~First~~\n- ~~Second~~\n- ~~Third~~")
        editor.undo.undo()
        precondition(editor.source == plain)
    }

    static func editProperty(_ target: String, in editor: SourceEditor) throws -> NSTextView {
        editor.layoutSubtreeIfNeeded()
        guard let panel = editor.frontmatter, let layout = panel.values.layoutManager,
            let container = panel.values.textContainer
        else { throw AppError("No properties panel") }
        let range = panel.values.string.ns.range(of: target)
        precondition(range.location != NSNotFound)
        let glyph = layout.glyphIndexForCharacter(at: range.location)
        let box = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let point = panel.values.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
        panel.values.mouseDown(
            with: NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 1, windowNumber: 0,
                context: nil, eventNumber: 1, clickCount: 2, pressure: 1)!)
        guard let field = panel.input, let input = field.currentEditor() as? NSTextView else {
            throw AppError("Double click didn't begin editing \(target)")
        }
        precondition(field.frame.width > 100 && field.frame.height >= 22 && panel.values.bounds.contains(field.frame))
        return input
    }

    private static func testPropertyInput() throws {
        let frame = NSRect(x: 0, y: 0, width: 920, height: 540)
        let host = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let editor = SourceEditor(frame: frame)
        host.contentView = editor
        let original = "---\nstatus: 'Draft' # comment\nempty:\ntags: [a, b]\n---\n# Heading\n\nBody"
        editor.load(original, path: "Properties.md", live: true)
        editor.focus(original.ns.range(of: "Body"), edit: false)
        let field = try editProperty("Draft", in: editor)
        precondition(field.string == "Draft" && field.selectedRange().length == 5)
        field.insertText("Approved", replacementRange: field.selectedRange())
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let saved = original.replacingOccurrences(of: "'Draft'", with: "'Approved'")
        precondition(editor.source == saved && editor.source.slice(editor.sourceSelection) == "Body")
        precondition(editor.frontmatter?.input == nil && !editor.text.string.contains("---"))
        editor.undo.undo()
        precondition(editor.source == original)
        editor.undo.redo()
        precondition(editor.source == saved)
        let empty = try editProperty("—", in: editor)
        empty.insertText("Don't save", replacementRange: empty.selectedRange())
        empty.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(editor.source == saved && editor.frontmatter?.input == nil)
        let key = try editProperty("empty", in: editor)
        key.insertText("owner", replacementRange: key.selectedRange())
        host.makeFirstResponder(editor.text)
        precondition(editor.source == saved.replacingOccurrences(of: "empty", with: "owner"))
        let tags = try editProperty("#a", in: editor)
        precondition(tags.string == "[a, b]")
        tags.insertText("[a, c]", replacementRange: tags.selectedRange())
        editor.setLive(false)
        precondition(editor.text.string == editor.source && editor.source.contains("tags: [a, c]"))
    }

    private static func testFrontmatter() throws {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 970, height: 540))
        let source = """
            ---
            title: 'Zirconia''s 🌞'
            tags: ["one, two", light]
            authors: ['D''Arcy, Jamie', "S. \\"Sam\\" Lee"]
            related: [[Other note]]
            owner:
              name: François
              info:
                home: Paris
            aliases:
              - Alpha
              - "β, γ"
            empty:
            description: |
              A line
              and another
            ---
            # Title

            Note body.
            """
        for note in [source, source.replacingOccurrences(of: "\n", with: "\r\n")] {
            editor.load(note, path: "Example.md", live: true)
            editor.layoutSubtreeIfNeeded()
            guard let panel = editor.frontmatter else { throw AppError("Missing properties in Live") }
            precondition(!panel.isHidden && panel.glass.style == .regular && panel.glass.frame == panel.bounds)
            precondition(!panel.values.isEditable && panel.values.isSelectable)
            precondition(editor.text.string.hasPrefix("Title") && !editor.text.string.contains("---"))
            precondition(panel.values.string.contains("title\nZirconia's 🌞\ntags\n#one, two  #light"))
            precondition(panel.values.string.contains("authors\nD'Arcy, Jamie · S. \"Sam\" Lee"))
            precondition(panel.values.string.contains("related\n[[Other note]]"))
            precondition(panel.values.string.contains("owner\nname: François\ninfo:\n  home: Paris"))
            precondition(panel.values.string.contains("aliases\nAlpha · β, γ\nempty\n—"))
            precondition(panel.values.string.hasSuffix("description\nA line\nand another"))
            precondition(editor.selectSearchMatch("francois") === panel.values)
            precondition(panel.values.string.slice(panel.values.selectedRange()) == "François")
            precondition(editor.text.string.hasPrefix("Title"))
            precondition(editor.selectSearchMatch("body") === editor.text)
            precondition(editor.source.slice(editor.sourceSelection) == "body")
            editor.setLive(false)
            precondition(editor.frontmatter == nil && editor.scroll.frame == editor.bounds)
            precondition(editor.text.string == note && editor.source == note)
            precondition(editor.selectSearchMatch("François") === editor.text)
            editor.focus(note.ns.range(of: "title"), edit: false)
            editor.setLive(true)
            precondition(editor.frontmatter != nil && editor.text.string.hasPrefix("Title"))
            precondition(editor.source == note)
        }
        let longValue = String(repeating: "egg🪴", count: 13)
        let fields = (0..<60).map { "property\($0): \(longValue)" }.joined(separator: "\n")
        let header = "---\n\(fields)\n---\n"
        editor.load(header + "Body", path: "Long.md", live: true)
        guard let panel = editor.frontmatter, let scroll = panel.values.enclosingScrollView else {
            throw AppError("Missing properties viewport")
        }
        editor.fullWidth = true
        var heights = [CGFloat]()
        for width: CGFloat in [470, 760, 1220] {
            editor.setFrameSize(NSSize(width: width, height: 540))
            editor.layoutSubtreeIfNeeded()
            precondition(!panel.isHidden && editor.bounds.contains(panel.frame))
            precondition(editor.scroll.frame.maxX < panel.frame.minX && editor.scroll.frame.width >= 240)
            precondition(scroll !== editor.scroll && scroll.documentVisibleRect.height < panel.values.frame.height)
            heights.append(panel.values.frame.height)
        }
        precondition(heights[0] > heights[2], "Long values should wrap as the panel narrows")
        panel.values.scrollToEndOfDocument(nil)
        let top = scroll.documentVisibleRect.minY
        precondition(top > 0 && editor.scroll.documentVisibleRect.minY == 0)
        editor.replace(editor.source.ns.range(of: "Body"), with: "Updated body", reveal: false)
        editor.layoutSubtreeIfNeeded()
        precondition(editor.frontmatter === panel && scroll.documentVisibleRect.minY == top)
        editor.replace(editor.source.ns.range(of: "property0"), with: "status", reveal: false)
        precondition(editor.frontmatter?.values.string.hasPrefix("status\n") == true)
        editor.replace(editor.model.blocks[0].range, with: "", reveal: false)
        editor.layoutSubtreeIfNeeded()
        precondition(editor.frontmatter == nil && editor.source == "Updated body")
        precondition(editor.scroll.frame == editor.bounds)
        editor.load("---\nstatus: Draft\n---\n", path: "Only.md", live: true)
        precondition(editor.frontmatter?.values.string == "status\nDraft" && editor.text.string.isEmpty)
        editor.load(source, path: "Example.txt", live: true)
        precondition(editor.frontmatter == nil && editor.scroll.frame == editor.bounds)
        checkFocus()
    }

    private static func testToolbar() throws {
        let toolbar = FormattingBar(frame: NSRect(x: 0, y: 0, width: 640, height: FormattingLayout.height))
        toolbar.fit(in: 640)
        toolbar.layoutSubtreeIfNeeded()
        let glass = toolbar.subviews.compactMap { $0 as? Glass }.first!
        precondition(glass.frame.height == 36 && glass.bounds.height == toolbar.bounds.height)
        precondition(glass.tintColor == nil && glass.style == .regular)
        #if compiler(>=6.4)
            if #available(macOS 27, *) { precondition(!glass.effectIsInteractive) }
        #endif
        for tool in FormattingTool.allCases {
            let tile = ToolbarTile(tool, strip: toolbar)
            precondition(tile.image != nil && tile.title == tool.title, tool.title)
            guard tile.intrinsicContentSize.width <= 116 && tile.intrinsicContentSize.height <= 60 else {
                throw AppError("Truncated palette label for \(tool.title)")
            }
        }
        guard let item = toolbar.moreMenu().item(withTitle: "Customize Toolbar…") else {
            throw AppError("Missing Customize Toolbar")
        }
        precondition(item.submenu == nil && item.action != nil)
        precondition(toolbar.buttons[.mermaid]?.isHidden == true)
        precondition(toolbar.buttons[.underline]?.isHidden == false)
        precondition(toolbar.buttons[.text]?.frame.midY == toolbar.buttons[.bold]?.frame.midY)
        precondition(toolbar.buttons[.textColor]?.image?.isTemplate == false)
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        editor.load("Sample", path: "Highlights.md", live: true)
        editor.focus(NSRange(location: 0, length: 6))
        toolbar.editor = editor
        toolbar.buttons[.underline]?.run?()
        precondition(editor.source == "<u>Sample</u>")
        toolbar.buttons[.underline]?.run?()
        precondition(editor.source == "Sample")
        toolbar.highlight.run?()
        precondition(editor.source == "==Sample==")
        let button = toolbar.highlight
        let point = toolbar.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
        guard let colors = toolbar.highlightMenu(at: point), colors.indexOfItem(withTitle: "Green") >= 0 else {
            throw AppError("Highlighter context menu was unreachable")
        }
        colors.performActionForItem(at: colors.indexOfItem(withTitle: "Green"))
        precondition(editor.source == "==green:Sample==")
        colors.performActionForItem(at: colors.indexOfItem(withTitle: "Remove Highlight"))
        precondition(editor.source == "Sample" && toolbar.highlightMenu(at: .zero) == nil)
        precondition(toolbar.buttons[.textColor]?.isHidden == false && toolbar.buttons[.font]?.isHidden == false)
        let foreground = toolbar.submenu(.textColor)!
        foreground.performActionForItem(at: foreground.indexOfItem(withTitle: "Red"))
        precondition(editor.source == "<span style=\"color:#E04343\">Sample</span>")
        let redInk = toolbar.buttons[.textColor]!.image!.tiffRepresentation
        foreground.performActionForItem(at: foreground.indexOfItem(withTitle: "Blue"))
        precondition(editor.source == "<span style=\"color:#3478F6\">Sample</span>")
        precondition(redInk != nil && toolbar.buttons[.textColor]!.image!.tiffRepresentation != redInk)
        foreground.performActionForItem(at: foreground.indexOfItem(withTitle: "Use Default Text Color"))
        precondition(editor.source == "Sample")
        let fonts = FontPicker()
        _ = fonts.view
        fonts.filter("menlo regular")
        precondition(fonts.faces.contains("Menlo-Regular") && fonts.table.numberOfRows == fonts.faces.count)
        fonts.choose = { [weak editor] in editor?.fontFace($0) }
        precondition(
            fonts.control(fonts.search, textView: editor.text, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        precondition(editor.source == "<span style=\"font-family:Menlo-Regular\">Sample</span>")
        editor.fontFace("Georgia")
        precondition(editor.source == "<span style=\"font-family:Georgia\">Sample</span>")
        editor.fontFace(nil)
        precondition(editor.source == "Sample")
        fonts.filter("zz-no-such-font-zz")
        precondition(fonts.table.numberOfRows == 0)
        let narrow: CGFloat = 176
        toolbar.fit(in: narrow)
        toolbar.layoutSubtreeIfNeeded()
        precondition(toolbar.buttons[.mermaid]?.isHidden == true)
        precondition(toolbar.moreMenu().items.filter { $0.title == FormattingTool.mermaid.title }.count == 1)
        toolbar.restore([])
        toolbar.layoutSubtreeIfNeeded()
        precondition(toolbar.highlightMenu(at: point) == nil)
        toolbar.appendOrReveal(.bold)
        toolbar.appendOrReveal(.spacer)
        toolbar.appendOrReveal(.spacer)
        toolbar.appendOrReveal(.bold)
        precondition(toolbar.tools == [.bold, .spacer, .spacer])
        toolbar.restoreDefaults()
        precondition(toolbar.tools == FormattingTool.standard)
        checkFocus()
    }

    private static func testSearch(sidebarOnly: Bool = false) throws {
        let nav = Navigator(frame: NSRect(x: 0, y: 0, width: 230, height: 640))
        precondition(nav.search.placeholderString == "Search" && nav.search.accessibilityLabel() == "Search")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("ViewChecks-\(UUID().uuidString)")
        let folder = path.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: path) }
        try Data("glass".utf8).write(to: folder.appendingPathComponent("Light.md"))
        try Data("glass wave".utf8).write(to: folder.appendingPathComponent("Color.md"))
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("One/Two"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Closed"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("Closed/Empty"), withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("One/Two/Deep.md"))
        try Data().write(to: folder.appendingPathComponent("Closed/Hidden.md"))
        let vault = try Vault(root: folder, cache: path.appendingPathComponent("cache"))
        try vault.scan()
        if !sidebarOnly { try testInlineLinks(vault) }
        nav.use(vault, expanded: ["One", "One/Two"], order: FileOrder())
        let loaded = Date().addingTimeInterval(4)
        while nav.row(for: "One/Two/Deep.md") == nil && loaded.timeIntervalSinceNow > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(nav.row(for: "One/Two/Deep.md") != nil)
        for _ in 0..<2 {
            nav.toggleFolders()
            precondition(nav.expandedPaths.isEmpty && nav.row(for: "One/Two/Deep.md") == nil)
            nav.toggleFolders()
            precondition(nav.expandedPaths.sorted() == ["One", "One/Two"])
            precondition(nav.row(for: "One/Two/Deep.md") != nil && nav.row(for: "Closed/Hidden.md") == nil)
        }
        nav.layoutSubtreeIfNeeded()
        testTreeHitAreas(nav)
        let results = nav.subviews.compactMap { $0 as? Results }.first!
        let scroll = results.subviews.compactMap { $0 as? NSScrollView }.first!
        let table = scroll.documentView as! NSTableView
        for (term, count) in [("glass", 2), ("wave", 1), ("missing", 0), ("glass", 2), ("", 0), ("wave", 1)] {
            nav.search.stringValue = term
            nav.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: nav.search))
            nav.layoutSubtreeIfNeeded()
            precondition(table.numberOfRows == 0)
            let deadline = Date().addingTimeInterval(4)
            while results.request.isPending && deadline.timeIntervalSinceNow > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            nav.layoutSubtreeIfNeeded()
            guard !results.request.isPending, results.isHidden == term.isEmpty,
                nav.resultCount == count, table.numberOfRows == count
            else {
                throw AppError("Wrong number of sidebar results for “\(term)”")
            }
            if count > 0 {
                precondition(table.selectedRow == 0 && table.bounds.width > 0 && scroll.bounds.height > 0)
                precondition(results.subviews.compactMap { $0 as? NSTextField }.allSatisfy(\.isHidden))
            }
        }
        try testConcurrentSearches(nav, results, vault)
        checkFocus()
    }

    private static func testConcurrentSearches(_ nav: Navigator, _ sidebar: Results, _ vault: Vault) throws {
        func wait(_ description: String, until ready: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(3)
            while !ready() && deadline.timeIntervalSinceNow > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            if !ready() { throw AppError("Timed out waiting for " + description) }
        }
        let body = String(repeating: "alpha ", count: 80_000) + "nightfall · blue light"
        try Data(body.utf8).write(to: vault.url("Large.txt"))
        try vault.refresh(["Large.txt"])
        // Hold all content readers. Exercise Quick Open's actual result list
        // and filename request without presenting its sheet.
        vault.searching.isSuspended = true
        defer { vault.searching.isSuspended = false }
        nav.beginSearch("a")
        try wait("the sidebar query to queue") { vault.searching.operationCount > 0 }
        let quick = Results(frame: NSRect(x: 0, y: 0, width: 548, height: 322))
        quick.layoutSubtreeIfNeeded()
        var opened = [String]()
        quick.activated = { opened.append($0.path) }
        quick.searchFiles("", vault: vault, includeContents: true)
        try wait("Quick Open's initial list") { !quick.isPending }
        precondition(quick.matches.count == 5)
        quick.searchFiles("nightfall", vault: vault, includeContents: false)
        try wait("a filename-only lookup") { !quick.isPending }
        precondition(quick.matches.isEmpty && quick.request.message == "No matches")
        quick.searchFiles("col", vault: vault, includeContents: true)
        quick.openSelected()
        quick.searchFiles("One/Two/de", vault: vault, includeContents: true)
        quick.openSelected()
        try wait("Quick Open's newest query") { !quick.request.isPending }
        precondition(opened == ["One/Two/Deep.md"] && quick.isPending && sidebar.request.isPending)
        quick.searchFiles("nightfall", vault: vault, includeContents: true)
        quick.openSelected()
        try wait("the name lookup ahead of the content lookup") { !quick.request.isPending }
        precondition(quick.isPending && opened.count == 1)
        nav.beginSearch("nightfall")
        vault.searching.isSuspended = false
        try wait("the content results") { !sidebar.request.isPending && !quick.isPending }
        precondition(opened == ["One/Two/Deep.md", "Large.txt"])
        precondition(quick.matches.first?.target == "nightfall")
        precondition(sidebar.matches.map(\.path) == ["Large.txt"])
        precondition(sidebar.matches[0].snippet.contains("nightfall"))
        quick.searchFiles("light", vault: vault, includeContents: true)
        try wait("filename and body matches") { !quick.isPending }
        precondition(quick.matches.map(\.path) == ["Light.md", "Large.txt"])
        precondition(quick.matches[0].target.isEmpty && quick.matches[1].snippet.contains("blue light"))
        quick.select(1)
        // New filenames can arrive ahead of an already selected body match.
        // Let the body query refresh first while the filename queue is busy.
        vault.searchingNames.isSuspended = true
        defer { vault.searchingNames.isSuspended = false }
        try Data("light".utf8).write(to: vault.url("Light bulb.md"))
        try vault.refresh(["Light bulb.md"])
        quick.refresh()
        try wait("updated matches during a name refresh") { quick.matches.contains { $0.path == "Light bulb.md" } }
        precondition(quick.request.isPending && quick.matches.contains { $0.path == "Large.txt" })
        vault.searchingNames.isSuspended = false
        try wait("the reordered filename results") { !quick.isPending }
        precondition(quick.matches.map(\.path) == ["Light.md", "Light bulb.md", "Large.txt"])
        quick.openSelected()
        precondition(opened.count == 3 && opened.last == "Large.txt")
        quick.searchFiles("\"blue light\"", vault: vault, includeContents: true)
        try wait("the quoted match") { !quick.isPending }
        precondition(quick.matches.first?.target == "blue light")
        quick.searchFiles("night bl", vault: vault, includeContents: true)
        try wait("nonadjacent prefixes") { !quick.isPending }
        precondition(quick.matches.first?.target == "night")
        // Filename matches must not exhaust the page reserved for document
        // text, even when a common word occurs in hundreds of paths.
        let paths = (0..<175).map { "Nightfall \($0).md" }
        for path in paths { try Data().write(to: vault.url(path)) }
        try vault.refresh(paths)
        quick.searchFiles("nightfall", vault: vault, includeContents: true)
        try wait("content behind a full page of filename matches") { !quick.isPending }
        guard quick.matches.count == 151 && quick.matches.last?.path == "Large.txt" else {
            throw AppError("Quick Open lost the body match among \(quick.matches.count) results")
        }
        quick.discard()
        precondition(quick.matches.isEmpty && !quick.isPending)
        quick.searchFiles("empty", vault: vault, includeContents: false)
        try wait("the file-only link picker") { !quick.isPending }
        precondition(quick.matches.isEmpty)
        quick.searchFiles("empty", vault: vault, includeContents: true)
        try wait("the empty Quick Open folder") { !quick.isPending }
        precondition(quick.matches.map(\.path) == ["Closed/Empty"] && quick.matches[0].directory)
        quick.discard()
        nav.select("Color.md")
        nav.beginSearch("empty")
        try wait("the empty sidebar folder") { !sidebar.isPending }
        precondition(sidebar.matches.map(\.path) == ["Closed/Empty"] && sidebar.matches[0].directory)
        sidebar.openSelected()
        try wait("a folder inside a previously collapsed parent") {
            nav.selectedEntries.map(\.path) == ["Closed/Empty"]
        }
        precondition(sidebar.request.query == nil && !nav.currentRowSelected)
        precondition(nav.expandedPaths.contains("Closed") && !nav.expandedPaths.contains("Closed/Empty"))
    }

    private static func testTreeHitAreas(_ nav: Navigator) {
        let tree = nav.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSOutlineView }.first!
        func event(
            _ point: NSPoint, _ flags: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .leftMouseDown
        ) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: tree.convert(point, to: nil), modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        var targets = [String]()
        nav.context = { items in
            targets = items.map(\.path)
            return nil
        }
        var opened = [String]()
        nav.openTab = { opened.append($0) }
        defer {
            nav.context = nil
            nav.openTab = nil
            tree.deselectAll(nil)
        }
        let arrow = tree.frameOfOutlineCell(atRow: nav.row(for: "One")!)
        _ = tree.menu(for: event(NSPoint(x: arrow.midX, y: arrow.midY)))
        precondition(targets == ["One"])
        for path in ["Light.md", "One/Two/Deep.md"] {
            let row = nav.row(for: path)!
            let cell = tree.frameOfCell(atColumn: 0, row: row)
            let center = NSPoint(x: cell.midX, y: cell.midY)
            _ = tree.menu(for: event(center))
            precondition(targets == [path])
            tree.mouseDown(with: event(center, .command))
            precondition(opened.last == path)
            tree.selectRowIndexes([nav.row(for: "Color.md")!], byExtendingSelection: false)
            for x in [CGFloat(11), cell.minX - 1, cell.maxX + 1, tree.bounds.maxX - 11] {
                let padding = NSPoint(x: x, y: cell.midY)
                _ = tree.menu(for: event(padding))
                precondition(targets == [path])
                tree.mouseDown(with: event(padding, .command))
                precondition(opened.last == path)
            }
            for x in [CGFloat(2), 9, tree.bounds.maxX - 9, tree.bounds.maxX - 2] {
                let outside = NSPoint(x: x, y: cell.midY)
                precondition(tree.row(at: outside) == row)
                _ = tree.menu(for: event(outside))
                precondition(targets.isEmpty)
                tree.mouseDown(with: event(outside, .shift))
                tree.mouseDown(with: event(outside, .command))
                tree.mouseDown(with: event(outside))
                precondition(nav.selectedEntries.map(\.path) == ["Color.md"])
            }
        }
        precondition(opened == Array(repeating: "Light.md", count: 5) + Array(repeating: "One/Two/Deep.md", count: 5))

        let last = tree.frameOfCell(atColumn: 0, row: nav.row(for: "Light.md")!)
        let inside = NSPoint(x: last.midX, y: last.midY)
        let pair = ["Color.md", "Light.md"]
        func selectPair() {
            tree.selectRowIndexes([nav.row(for: "Color.md")!], byExtendingSelection: false)
            let shift = event(inside, .shift)
            nav.prepareForClick(shift)
            tree.mouseDown(with: shift)
            precondition(nav.selectedEntries.map(\.path) == pair)
        }
        selectPair()
        nav.prepareForClick(event(inside))  // A potential group drag.
        let context = event(inside, type: .rightMouseDown)
        nav.prepareForClick(context)
        _ = tree.menu(for: context)
        precondition(targets == pair)
        let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        tree.keyDown(with: escape)
        precondition(nav.selectedEntries.isEmpty)

        let other = tree.frameOfCell(atColumn: 0, row: nav.row(for: "One/Two/Deep.md")!)
        let anotherNode = NSPoint(x: other.midX, y: other.midY)
        for point in [
            NSPoint(x: 9, y: last.midY), NSPoint(x: tree.bounds.maxX - 9, y: last.midY),
            NSPoint(x: last.midX, y: last.maxY + 10), NSPoint(x: tree.bounds.maxX + 120, y: last.midY),
            NSPoint(x: last.midX, y: -40), anotherNode,
        ] {
            selectPair()
            nav.prepareForClick(event(point))
            precondition(nav.selectedEntries.isEmpty)
        }
        selectPair()
        let extend = event(anotherNode, .shift)
        nav.prepareForClick(extend)
        tree.mouseDown(with: extend)
        precondition(nav.selectedEntries.map(\.path) == ["One/Two/Deep.md", "Color.md"])
        tree.cancelOperation(nil)
        precondition(nav.selectedEntries.isEmpty)
    }

    private static func testInlineLinks(_ vault: Vault) throws {
        let frame = NSRect(x: 0, y: 0, width: 640, height: 440)
        let host = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer {
            host.contentView = nil
            host.close()
        }
        let editor = SourceEditor(frame: frame)
        host.contentView = editor
        editor.suggestions.repository = { vault }
        let text = editor.text
        func start(_ s: String, offset: Int? = nil, live: Bool = true) {
            editor.load(s, path: "Light.md", live: live)
            editor.layoutSubtreeIfNeeded()
            editor.focus(NSRange(location: offset ?? s.units, length: 0))
        }
        func type(_ s: String) { text.insertText(s, replacementRange: text.selectedRange()) }
        func waitForResults() {
            let limit = Date().addingTimeInterval(3)
            while editor.suggestions.pending && limit.timeIntervalSinceNow > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(!editor.suggestions.pending && host.firstResponder === text)
        }
        start("- look at ")
        type("[")
        type("[")
        waitForResults()
        precondition(editor.suggestions.entries.count == 3)
        let panel = editor.subviews.compactMap { $0 as? Glass }.first!
        precondition(!panel.isHidden && editor.bounds.contains(panel.frame))
        text.doCommand(by: #selector(NSResponder.moveDown(_:)))
        precondition(editor.suggestions.index == 1)
        text.doCommand(by: #selector(NSResponder.moveUp(_:)))
        precondition(editor.suggestions.index == 0)
        type("D")
        type("ee")
        type("p")
        waitForResults()
        precondition(editor.suggestions.entries.map(\.path) == ["One/Two/Deep.md"])
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(editor.source == "- look at [[/One/Two/Deep.md|Deep]]")
        precondition(panel.superview == nil && editor.suggestions.entries.isEmpty)
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(editor.source.hasPrefix("\t- look at "))
        start("![[]]", offset: 3, live: false)
        type("Color")
        precondition(editor.suggestions.pending)
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        waitForResults()
        precondition(editor.source == "![[/Color.md]]")
        start("[[#Topic|old title]]", offset: 2)
        type("Deep")
        waitForResults()
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(editor.source == "[[/One/Two/Deep.md#Topic|old title]]")
        start("- ")
        type("[[notfound")
        waitForResults()
        precondition(editor.suggestions.entries.isEmpty)
        text.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(editor.source == "\t- [[notfound")
        start("~~~js\nlet x = \n~~~", offset: 14)
        type("[[")
        precondition(!editor.suggestions.pending)
        start("")
        type("[[Color")
        text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(!editor.suggestions.pending)
        type("]]")
        precondition(editor.source == "[[Color]]")
        start("")
        type("[[Hidden")
        start("A different note")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        precondition(editor.source == "A different note" && editor.suggestions.entries.isEmpty)
        precondition(LinkDraft("\\[[", caret: 3) == nil)
        precondition(LinkDraft("[[Title|alias", caret: 13) == nil)
        precondition(LinkDraft("[[C", caret: 3)?.link(to: Entry(path: "C# [1].md")) == "[[/C%23 %5B1%5D.md]]")
        checkFocus()
    }

    private static func testMathInput() {
        let frame = NSRect(x: 0, y: 0, width: 620, height: 440)
        let host = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer {
            host.contentView = nil
            host.close()
        }
        let editor = SourceEditor(frame: frame)
        host.contentView = editor
        let text = editor.text
        func start(_ s: String) {
            editor.load(s, path: "Math notes.md", live: true)
            editor.layoutSubtreeIfNeeded()
            editor.focus(NSRange(location: s.units, length: 0))
        }
        func type(_ s: String) { text.insertText(s, replacementRange: text.selectedRange()) }
        func tab() { text.doCommand(by: #selector(NSResponder.insertTab(_:))) }
        func awaitAnswer(_ result: String) {
            let limit = Date().addingTimeInterval(3)
            while editor.suggestions.answer == nil && limit.timeIntervalSinceNow > 0 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(editor.suggestions.answer == result && host.firstResponder === text)
            let hint = editor.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == result }
            precondition(hint?.isHidden == false && hint?.textColor == .secondaryLabelColor)
            precondition(editor.bounds.contains(hint!.frame))
        }
        start("12*8")
        type("=")
        awaitAnswer("96")
        precondition(text.string == "12*8=" && editor.source == text.string)
        type("97")
        precondition(editor.suggestions.answer == nil && editor.source == "12*8=97")
        start("- 12*8")
        type("=")
        tab()
        precondition(editor.source == "- 12*8=96<!--calc-->" && text.string == "- 12*8=96")
        precondition(editor.sourceSelection == NSRange(location: editor.source.units, length: 0))
        editor.undo.undo()
        precondition(editor.source == "- 12*8=")
        editor.undo.redo()
        precondition(editor.source == "- 12*8=96<!--calc-->")
        text.deleteBackward(nil)
        precondition(editor.source == "- 12*8=9" && editor.suggestions.answer == nil)
        start("- missing")
        type("=")
        tab()
        precondition(editor.source == "\t- missing=")
        start("x = 3\nspeed = 4 * x\nspeed * 8")
        type("=")
        awaitAnswer("96")
        tab()
        precondition(text.string == "x = 3\nspeed = 4 * x\nspeed * 8=96")
        let first = editor.source
        editor.replace(first.ns.range(of: "3"), with: "42")
        precondition(text.string == "x = 42\nspeed = 4 * x\nspeed * 8=1344")
        let second = editor.source
        editor.undo.undo()
        precondition(editor.source == first)
        editor.undo.redo()
        precondition(editor.source == second)
        editor.replace(second.ns.range(of: "* 8"), with: "/ 0")
        precondition(text.string.hasSuffix("speed / 0=?"))
        editor.undo.undo()
        precondition(editor.source == second)
        editor.setLive(false)
        precondition(text.string.hasSuffix("speed * 8=1344<!--calc-->"))
        editor.setLive(true)
        precondition(!text.string.contains("<!--"))
        // Reopen a note edited elsewhere and update results before and
        // after the active line without disturbing the user's selection.
        start("📏: speed*8=1<!--calc-->\nspeed=2*x\nx=3\nx*10=1<!--calc-->")
        let old = editor.source
        precondition(
            text.string == "📏: speed*8=48\nspeed=2*x\nx=3\nx*10=30",
            "Live \(text.string.debugDescription), source \(editor.source.debugDescription)")
        var saved = ""
        editor.onChanged = { saved = $0 }
        editor.focus(NSRange(location: old.ns.range(of: "x=3").location + 2, length: 1))
        type("202")
        let limit = Date().addingTimeInterval(3)
        while !saved.contains("2020<!--") && limit.timeIntervalSinceNow > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(text.string == "📏: speed*8=3232\nspeed=2*x\nx=202\nx*10=2020")
        precondition(saved == editor.source && saved.contains("3232<!--calc-->"))
        precondition(editor.sourceSelection.location == saved.ns.range(of: "x=202").end)
        let revised = saved
        for _ in 0..<2 {
            editor.undo.undo()
            precondition(editor.source == old && saved == old)
            editor.undo.redo()
            precondition(editor.source == revised && saved == revised)
        }
        editor.focus(NSRange(location: revised.ns.range(of: "x=202").location + 2, length: 3))
        type("5")
        editor.finishCalculations()
        precondition(text.string == "📏: speed*8=80\nspeed=2*x\nx=5\nx*10=50")
        precondition(saved == editor.source)
        editor.onChanged = nil
        // Two disjoint edits before the debounced calculation finishes.
        start("x*y=6<!--calc-->\nx=2\ny=3")
        let initial = editor.source
        editor.focus(NSRange(location: editor.source.ns.range(of: "x=2").end - 1, length: 1))
        type("23")
        editor.focus(NSRange(location: editor.source.ns.range(of: "y=3").end - 1, length: 1))
        type("4")
        editor.finishCalculations()
        precondition(text.string == "x*y=92\nx=23\ny=4")
        for _ in 0..<3 {
            editor.undo.undo()
            precondition(text.string == "x*y=69\nx=23\ny=3")
            editor.undo.undo()
            precondition(editor.source == initial, editor.source)
            editor.undo.redo()
            precondition(text.string == "x*y=69\nx=23\ny=3")
            editor.undo.redo()
            precondition(text.string == "x*y=92\nx=23\ny=4")
        }
        // Alternate input widths across multiple pending and completed
        // parses, then walk the entire history without losing coordinates.
        var states = [text.string]
        var x = 23
        var y = 4
        for (i, value) in [1, 114, 900, 81, 6, 3, 11, 20, 4, 5, 160].enumerated() {
            let editX = i.isMultiple(of: 2)
            let oldValue = String(editX ? x : y)
            let start = editor.source.ns.range(of: editX ? "x=" : "y=", options: .backwards).end
            editor.focus(NSRange(location: start, length: oldValue.units))
            type(String(value))
            if editX { x = value } else { y = value }
            if i.isMultiple(of: 3) { editor.finishCalculations() }
            states.append("x*y=\(x*y)\nx=\(x)\ny=\(y)")
        }
        editor.finishCalculations()
        precondition(text.string == states.last!)
        for _ in 0..<2 {
            for expected in states.dropLast().reversed() {
                editor.undo.undo()
                precondition(text.string == expected, "\(text.string) instead of \(expected)")
            }
            for expected in states.dropFirst() {
                editor.undo.redo()
                precondition(text.string == expected, "\(text.string) instead of \(expected)")
            }
        }
        start("2*3")
        type("=")
        type("manual")
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        precondition(editor.suggestions.answer == nil && editor.source == "2*3=manual")
        start("2*3")
        type("=")
        text.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        precondition(editor.suggestions.answer == nil && editor.source == "2*3=")
        checkFocus()
    }

    private static func testStableScrolling() {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 800, height: 610))
        let source = (0..<130).map {
            "## Section \($0)\n\n- One\n- Two\n- Three\n\n" + String(repeating: "wrapped text ", count: 13) + "\n\n"
        }.joined()
        editor.load(source, path: "Scrolling.md", live: true)
        let scroll = editor.scroll
        let text = editor.text
        let clip = scroll.contentView
        for width: CGFloat in [800, 540] {
            editor.setFrameSize(NSSize(width: width, height: 610))
            editor.layoutSubtreeIfNeeded()
            let height = text.frame.height
            precondition(height > 10000)
            for fraction in [0, 0.25, 0.73, 0.93, 0.97, 0.99, 0.999, 1, 0.3, 0] {
                let target = (height - clip.frame.height) * fraction
                clip.scroll(to: NSPoint(x: 0, y: target))
                scroll.reflectScrolledClipView(clip)
                text.layoutManager!.ensureLayout(forBoundingRect: scroll.documentVisibleRect, in: text.textContainer!)
                precondition(text.frame.height == height, "Scroll range changed while decelerating")
                precondition(abs(scroll.documentVisibleRect.minY - target) <= 1)
            }
        }
    }

    private static func testCaret() {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 720, height: 600))
        editor.layoutSubtreeIfNeeded()
        let text = editor.text
        func checkBody() {
            let at = text.selectedRange().location
            let font = text.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont
            let typing = text.typingAttributes[.font] as? NSFont
            precondition(font?.pointSize == editor.fontSize && typing?.pointSize == editor.fontSize)
        }
        editor.load("# Test\n\n\n- Test\n\n# Next", path: "Caret.md", live: true)
        for position in [7, 8, 7, 8] {
            editor.focus(NSRange(location: position, length: 0))
            checkBody()
        }
        editor.focus(editor.source.ns.range(of: "- Test"))
        text.deleteBackward(nil)
        precondition(editor.source == "# Test\n\n\n\n\n# Next")
        checkBody()
        editor.focus(editor.sourceSelection)
        checkBody()
        editor.load("# Heading\n\nBody\n\n- Text\n\n", path: "Caret.md", live: true)
        editor.focus(NSRange(location: editor.source.units, length: 0))
        text.deleteBackward(nil)
        precondition((text.typingAttributes[.font] as? NSFont)?.pointSize == editor.fontSize)
        editor.focus(editor.sourceSelection)
        precondition((text.typingAttributes[.font] as? NSFont)?.pointSize == editor.fontSize)

        let find = FindBar(frame: NSRect(x: 0, y: 0, width: 720, height: 44))
        find.editor = editor
        for (query, expected) in [("body", 1), ("heading", 1), ("missing", 0), ("", 0), ("Text", 1)] {
            find.field.stringValue = query
            find.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: find.field))
            precondition(find.matchCount == expected)
            if expected > 0 {
                precondition(editor.source.slice(editor.sourceSelection).lowercased() == query.lowercased())
            }
        }
        checkFocus()
    }

    private static func testTableSizing() throws {
        let frame = NSRect(x: 0, y: 0, width: 610, height: 300)
        let host = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let description = "A long cell with enough words to wrap over two or more lines in the initial column."
        let table = try TableWidget(raw: "| Label | Qty |\n| --- | --- |\n| \(description) | =3*2 |\n| B | 1 |")
        let original = table.sheet.source
        host.contentView = table
        table.layoutSubtreeIfNeeded()
        let grid = table.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
        func border(_ view: NSView, at position: NSPoint, drag: NSPoint? = nil) {
            func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(
                    with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 1,
                    windowNumber: 0, context: nil, eventNumber: 1, clickCount: drag == nil ? 2 : 1, pressure: 1)!
            }
            view.mouseDown(with: event(.leftMouseDown, position))
            if let drag { view.mouseDragged(with: event(.leftMouseDragged, drag)) }
            view.mouseUp(with: event(.leftMouseUp, drag ?? position))
            table.layoutSubtreeIfNeeded()
        }
        let header = grid.headerView!
        let first = header.headerRect(ofColumn: 1)
        let width = grid.tableColumns[1].width
        border(header, at: NSPoint(x: first.maxX - 1, y: first.midY), drag: NSPoint(x: first.maxX - 36, y: first.midY))
        precondition(grid.tableColumns[1].width == width - 35 && !table.isActive)
        var cell = grid.frameOfCell(atColumn: 1, row: 0)
        border(grid, at: NSPoint(x: cell.maxX + 1, y: cell.midY), drag: NSPoint(x: cell.maxX + 36, y: cell.midY))
        precondition(grid.tableColumns[1].width == width)
        cell = grid.frameOfCell(atColumn: 1, row: 0)
        let rowEdge = NSPoint(x: cell.midX, y: cell.maxY - 1)
        border(grid, at: rowEdge, drag: NSPoint(x: rowEdge.x, y: rowEdge.y + 95))
        let tall = grid.rect(ofRow: 0)
        precondition(tall.height == 125 && !table.isActive)
        border(grid, at: NSPoint(x: 30, y: tall.maxY - 1))
        precondition(grid.rect(ofRow: 0).height > 40 && grid.rect(ofRow: 0).height < 125)
        let second = header.headerRect(ofColumn: 2)
        border(header, at: NSPoint(x: second.maxX - 2, y: second.midY))
        precondition(grid.tableColumns[2].width < 100 && !table.isActive)
        let current = grid.rect(ofRow: 0)
        border(grid, at: NSPoint(x: 30, y: current.maxY - 1), drag: NSPoint(x: 30, y: 29))
        precondition(grid.rect(ofRow: 0).height == 30)
        precondition(table.sheet.source == original)
        func run(_ title: String) {
            let menu = table.menuForSelection()
            let index = menu.indexOfItem(withTitle: title)
            precondition(index >= 0)
            menu.performActionForItem(at: index)
            table.layoutSubtreeIfNeeded()
        }
        table.select(0, -1)
        let start = table.preferredSize(width: frame.width)
        run("Fit Row to Contents")
        let wrapped = grid.rect(ofRow: 0).height
        precondition(wrapped > 40 && table.preferredSize(width: frame.width).height > start.height)
        table.select(-1, 0)
        run("Fit Column to Contents")
        let wide = grid.tableColumns[1].width
        precondition(wide > 360 && grid.rect(ofRow: 0).height == wrapped)
        run("Fit Table to Contents")
        precondition(grid.rect(ofRow: 0).height <= 30 && grid.tableColumns[2].width < 100)
        precondition(table.sheet.source == original)
        precondition(table.apply("insertColumn", atColumn: 0))
        table.layoutSubtreeIfNeeded()
        precondition(grid.tableColumns[2].width == wide)
        precondition(table.apply("deleteColumn", atColumn: 0))
        table.layoutSubtreeIfNeeded()
        precondition(grid.tableColumns[1].width == wide)
    }

    private static func testTableInput() throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 680, height: 240)
        let host = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer {
            host.contentView = nil
            host.close()
        }
        let source = "| Unit | Qty | Cost |\n|---|---|---|\n| 6 | 2 | =A1*B1 |\n| 8 | 1 | =A2*B2 |"
        let table = try TableWidget(raw: source)
        host.contentView = table
        table.layoutSubtreeIfNeeded()
        guard let grid = table.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView as? NSTableView else {
            throw AppError("Missing table grid")
        }
        func click(_ row: Int, _ column: Int, count: Int = 1, eventType: NSEvent.EventType = .leftMouseDown) {
            let target: NSView = row == -1 ? grid.headerView! : grid
            let cell =
                row == -1
                ? grid.headerView!.headerRect(ofColumn: column + 1)
                : grid.frameOfCell(atColumn: column + 1, row: row)
            let point = target.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil)
            let event = NSEvent.mouseEvent(
                with: eventType, location: point, modifierFlags: [], timestamp: 1, windowNumber: 0, context: nil,
                eventNumber: 1, clickCount: count, pressure: 1)!
            if row >= 0 {
                let hit = table.hitTest(table.superview!.convert(point, from: nil))
                precondition(hit === grid, "A cell label intercepted the click")
            }
            switch eventType {
            case .leftMouseDragged: target.mouseDragged(with: event)
            case .leftMouseUp: target.mouseUp(with: event)
            default: target.mouseDown(with: event)
            }
        }
        click(0, 2, count: 2)
        guard let field = host.firstResponder as? NSTextView, field.isFieldEditor, field.string == "=A1*B1" else {
            throw AppError("Double-click editing did not show the source formula")
        }
        field.insertText("=A1+B1", replacementRange: NSRange(location: 0, length: field.string.units))
        host.makeFirstResponder(nil)
        precondition(table.sheet.values[0][2] == "8" && !table.isActive)
        click(0, 1)
        guard host.firstResponder === grid,
            let key = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "9", charactersIgnoringModifiers: "9", isARepeat: false, keyCode: 25)
        else { throw AppError("The table did not take focus") }
        grid.keyDown(with: key)
        guard (host.firstResponder as? NSTextView)?.string == "9" else { throw AppError("First keystroke lost") }
        host.makeFirstResponder(nil)
        precondition(table.sheet.rows[0][1] == "9" && table.sheet.values[0][2] == "15")
        for (row, col, name) in [(1, -1, "South"), (-1, 1, "Count")] {
            click(row, col, count: 2)
            let field = host.firstResponder as! NSTextView
            field.insertText(name, replacementRange: field.selectedRange())
            host.makeFirstResponder(nil)
        }
        precondition(table.sheet.headers == ["Unit", "Count", "Cost"] && table.sheet.rowTitles == ["", "South"])
        precondition(table.sheet.rows[1] == ["8", "1", "=A2*B2"])
        let reopened = try Sheet.read(table.sheet.source)
        precondition(reopened.rowTitles == ["", "South"] && reopened.values[0][2] == "15")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        click(1, 2)
        click(0, 1, eventType: .leftMouseDragged)
        click(0, 1, eventType: .leftMouseUp)
        precondition(table.selectedValues == "9\t15\n1\t8")
        precondition(table.menuForSelection().item(withTitle: "Cut") != nil)
        table.writeSelection(to: board, cut: true)
        precondition(board.string(forType: .string) == "9\t15\n1\t8")
        precondition(table.sheet.rows == [["6", "", ""], ["8", "", ""]])
        table.paste(from: board)
        precondition(table.sheet.rows == reopened.rows)
        table.select(0, 1)
        precondition(table.handleKey(125, shift: true) && table.handleKey(124, shift: true))
        precondition(table.selectedValues == "9\t15\n1\t8")
        var edits = 0
        table.onChange = { _ in edits += 1 }
        click(0, 1)
        click(0, 0, eventType: .leftMouseDragged)
        click(0, 0, eventType: .leftMouseUp)
        precondition(edits == 1 && table.sheet.rows[0] == ["9", "=A1+A1", ""])
        table.select(0, 0)
        precondition(table.apply("paste", value: "6\t9\t=A1+B1\n8\t1\t=A2*B2"))
        table.onChange = nil
        table.select(-1, 2)
        table.writeSelection(to: board, cut: false)
        precondition(board.string(forType: .string) == "Cost\n15\n8")
        table.writeSelection(to: board, cut: true)
        precondition(table.sheet.headers == ["Unit", "Count"])
        precondition(table.apply("column"))
        table.select(1, 2)
        table.paste(from: board)
        precondition(table.sheet.rows == reopened.rows && table.sheet.headers == reopened.headers)
        table.select(1, -1)
        table.writeSelection(to: board, cut: false)
        precondition(board.string(forType: .string) == "South\t8\t1\t8")
        table.writeSelection(to: board, cut: true)
        precondition(table.sheet.rowTitles == [""])
        precondition(table.apply("row"))
        table.select(1, 2)
        table.paste(from: board)
        precondition(table.sheet.rows == reopened.rows && table.sheet.rowTitles == reopened.rowTitles)
        table.select(1, 1)
        table.writeSelection(to: board, cut: true)
        precondition(table.sheet.rows[1][1].isEmpty && board.string(forType: .string) == "1")
        table.paste(from: board)
        precondition(table.sheet.rows == reopened.rows)
        click(1, 2, count: 2)
        (host.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(table.row == 1 && table.col == 3 && table.sheet.headers.count == 4)
        host.makeFirstResponder(nil)
        click(-1, 3, count: 2)
        let last = host.firstResponder as! NSTextView
        last.insertText("Final", replacementRange: last.selectedRange())
        last.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(table.sheet.headers[3] == "Final" && table.sheet.headers.count == 5 && table.col == 4)
        host.makeFirstResponder(nil)
        table.select(-1, 4)
        precondition(table.handleKey(51) && table.sheet.headers.count == 4)
        table.select(0, -1)
        precondition(table.handleKey(117) && table.sheet.rowTitles == ["South"])
        precondition(table.sheet.rows[0][2] == "=A1*B1")
        checkFocus()
    }

    private static func testTableInsideNote() throws {
        let frame = NSRect(x: 0, y: 0, width: 620, height: 440)
        let host = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        defer {
            host.contentView = nil
            host.close()
        }
        let editor = SourceEditor(frame: frame)
        editor.makeBlock = { block, source in block.kind == "table" ? try? TableWidget(raw: source) : nil }
        host.contentView = editor
        let raw = "Before\n\n| Count | Total |\n| --- | --- |\n| 3 | =A1*2 |\n\nAfter"
        let start = raw.ns.range(of: "| Count").location
        editor.load(raw, path: "Costs.md", live: true)
        editor.layoutSubtreeIfNeeded()
        guard let widget = editor.blockView(at: start) as? TableWidget else { throw AppError("Missing live table") }
        widget.select(0, 0, edit: true)
        let field = host.firstResponder as! NSTextView
        field.insertText("14", replacementRange: field.selectedRange())
        field.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(widget.sheet.values[0] == ["14", "28"] && editor.source.contains("| 14 | =A1*2 |"))
        precondition(editor.blockView(at: start) === widget)
        guard let total = host.firstResponder as? NSTextView, total.isFieldEditor, total.string == "=A1*2"
        else { throw AppError("Lost live formula field on Tab") }
        total.insertText("=A1*3", replacementRange: total.selectedRange())
        total.doCommand(by: #selector(NSResponder.insertTab(_:)))
        precondition(widget.sheet.headers.count == 3 && widget.sheet.values[0][1] == "42")
        let third = host.firstResponder as! NSTextView
        third.insertText("ok", replacementRange: third.selectedRange())
        third.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(widget.sheet.rows.count == 2 && editor.source.contains("| 14 | =A1*3 | ok |"))
        precondition(host.firstResponder is NSTableView && widget.row == 1 && widget.col == 2)
        for command in [#selector(NSText.copy(_:)), #selector(NSText.cut(_:)), #selector(NSText.paste(_:))] {
            precondition(host.firstResponder?.responds(to: command) == true)
        }
        widget.select(0, -1, edit: true)
        let title = host.firstResponder as! NSTextView
        title.insertText("North", replacementRange: title.selectedRange())
        host.makeFirstResponder(editor.text)
        precondition(!widget.isActive && widget.sheet.rowTitles[0] == "North")
        precondition(editor.source.contains("| North | 14 | =A1*3 | ok |") && editor.source.hasSuffix("\n\nAfter"))
        precondition(editor.blockView(at: start) === widget && widget.sheet.values[0][1] == "42")
        editor.undo.undo()
        precondition(!editor.source.contains("North") && editor.source.contains("| 14 | =A1*3 | ok |"))
        editor.undo.undo()
        editor.undo.undo()
        editor.undo.undo()
        precondition(editor.source == raw && editor.blockView(at: start) is TableWidget)
        checkFocus()
    }

    private static func testInlineDiagrams() {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 680, height: 540))
        editor.makeBlock = { block, _ in block.kind == "mermaid" ? DiagramWidget(block: block) : nil }
        let source = "Flow\n\n~~~~Mermaid title\nflowchart LR\n    A-->B\n~~~~\n\nAfter"
        editor.load(source, path: "Flow.mdx", live: true)
        let start = source.ns.range(of: "~~~~").location
        let diagram = editor.blockView(at: start) as! DiagramWidget
        precondition(diagram.hitTest(NSPoint(x: diagram.frame.midX, y: diagram.frame.midY)) === diagram)
        precondition(diagram.accessibilityPerformPress())
        precondition(
            editor.text.string == source && editor.sourceSelection.location == source.ns.range(of: "flowchart").location
        )
        editor.focus(source.ns.range(of: "A-->B"))
        editor.text.insertText("First-->Last", replacementRange: editor.text.selectedRange())
        editor.focus(NSRange(location: editor.source.units, length: 0))
        precondition(editor.blockView(at: start) is DiagramWidget && !editor.text.string.contains("flowchart"))
        precondition(editor.source == source.replacingOccurrences(of: "A-->B", with: "First-->Last"))
        editor.undo.undo()
        precondition(editor.source == source)
        editor.load("", path: "New.md", live: true)
        editor.insertDiagram()
        precondition(editor.source.slice(editor.sourceSelection).hasPrefix("flowchart LR"))
        precondition(editor.text.string == editor.source)
        editor.undo.undo()
        precondition(editor.source.isEmpty)
    }

    private static func testCube() {
        var camera = ModelCamera()
        let original = camera.scale
        for precise in [true, false] {
            camera.zoom(by: ModelCamera.scrollFactor(1, precise: precise), around: .zero)
            precondition(camera.scale > original)
            camera.zoom(by: ModelCamera.scrollFactor(-1, precise: precise), around: .zero)
            precondition(abs(camera.scale - original) < 0.0001)
        }
        var directions = Set<SIMD3<Float>>()
        let bounds = NSRect(x: 0, y: 0, width: 116, height: 116)
        for face in ModelCamera.Face.allCases {
            camera.align(face)
            let plane = CubeFace(face, rotation: camera.rotation, bounds: bounds)!
            precondition(plane.direction(at: NSPoint(x: 58, y: 58)) == face.normal)
            for x in [-0.8, 0, 0.8] as [CGFloat] {
                for y in [-0.8, 0, 0.8] as [CGFloat] {
                    let local = NSPoint(x: x * plane.side, y: y * plane.side)
                    let vector = plane.direction(at: local.applying(plane.transform))!
                    precondition(plane.region(vector)?.contains(local) == true)
                    directions.insert(vector)
                    camera.align(direction: vector)
                    precondition(camera.rotation.act(simd_normalize(vector)).z > 0.9999)
                }
            }
        }
        precondition(directions.count == 26)
    }

    private static func testImageFit() {
        let image = NSImage(size: NSSize(width: 600, height: 1200))
        let view = ImageViewport(image: image, label: "Portrait", embedded: false)
        view.setFrameSize(NSSize(width: 800, height: 500))
        view.layoutSubtreeIfNeeded()
        let doc = view.documentView!
        precondition(doc.frame.size == NSSize(width: 250, height: 500), String(describing: doc.frame))
        precondition(abs(view.contentView.bounds.midX - doc.frame.midX) < 1)
        view.zoom(1)
        precondition(doc.frame.height == 625 && doc.frame.width * 2 == doc.frame.height)
        view.zoom(-1)
        precondition(view.zoomFactor == 1)
        view.setFrameSize(NSSize(width: 250, height: 800))
        view.layoutSubtreeIfNeeded()
        precondition(doc.frame.size == NSSize(width: 250, height: 500))
        view.setZoom(4, around: NSPoint(x: 80, y: 400))
        precondition(abs(view.contentView.bounds.minX - 240) < 1)
        view.zoom(0)
        precondition(doc.frame.width == 250 && abs(view.contentView.bounds.midY - doc.frame.midY) < 1)
        precondition(ImageViewport.fitted(NSSize(width: 4000, height: 1000), within: view.contentSize).height == 62.5)
    }

    private static func testFencedTyping() {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 740, height: 600))
        editor.layoutSubtreeIfNeeded()
        let text = editor.text
        let layout = text.layoutManager!
        func metrics() -> [CGFloat] {
            layout.ensureLayout(for: text.textContainer!)
            let glyph = layout.glyphIndexForCharacter(at: text.selectedRange().location)
            let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let heading = layout.glyphIndexForCharacter(at: text.string.ns.range(of: "Following").location)
            let after = layout.lineFragmentRect(forGlyphAt: heading, effectiveRange: nil)
            return [line.minY, line.height, layout.location(forGlyphAt: glyph).x, after.minY]
        }
        for language in ["mermaid", "swift"] {
            let source = "## Example\n\n~~~\(language)\nflowchart LR\n A[Idea] --> B[Note]\n~~~\n\n## Following\n"
            editor.load(source, path: "Diagram.md", live: true)
            editor.focus(NSRange(location: source.ns.range(of: "Note").end, length: 0))
            for key in ["T", "e", "s", "t", "\n", "# comment", "🙂"] {
                let code = NSFont.monospacedSystemFont(ofSize: editor.fontSize - 2, weight: .regular)
                precondition((text.typingAttributes[.font] as? NSFont) == code)
                text.insertText(key, replacementRange: text.selectedRange())
                let immediate = metrics()
                editor.focus(editor.sourceSelection)
                precondition(metrics() == immediate, "A \(language) source line moved after parsing \(key)")
            }
        }
    }

    private static func testHeadingDisclosure() {
        let frame = NSRect(x: 0, y: 0, width: 670, height: 580)
        let host = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let editor = SourceEditor(frame: frame)
        host.contentView = editor
        let text = editor.text
        let layout = text.layoutManager!
        func gutter(_ title: String) -> NSPoint {
            layout.ensureLayout(for: text.textContainer!)
            let offset = text.string.ns.range(of: title).location
            precondition(offset != NSNotFound, "Expected visible text " + title)
            let glyph = layout.glyphIndexForCharacter(at: offset)
            let rect = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            return NSPoint(x: text.textContainerOrigin.x - 11, y: rect.midY + text.textContainerOrigin.y)
        }
        func event(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: text.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: host.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        func button() -> ActionButton? {
            text.subviews.compactMap { $0 as? ActionButton }.first { !$0.isHidden }
        }
        func hover(_ point: NSPoint) -> ActionButton? {
            text.mouseMoved(with: event(.mouseMoved, at: point))
            return button()
        }
        let note = """
            ---
            author: Someone
            ---
            # **Parent** 🌿
            ## Nested
            Child body

            # Peer
            Sibling body
            # Empty

            # Last
            """
        editor.load(note, path: "Nested.md", live: true)
        editor.layoutSubtreeIfNeeded()
        text.updateTrackingAreas()
        let initial = text.frame
        let nested = gutter("Nested")
        precondition(button() == nil && hover(gutter("Child body")) == nil)
        precondition(hover(gutter("Last")) == nil && hover(gutter("Empty")) == nil)
        precondition(hover(NSPoint(x: nested.x + 12, y: nested.y)) == nil)
        let collapse = hover(nested)!
        precondition(collapse.toolTip == "Collapse section" && collapse.frame.contains(nested))
        precondition(initial == text.frame && text.hitTest(text.convert(nested, to: text.superview)) === collapse)
        collapse.performClick(nil)
        precondition(!text.string.contains("Child body") && text.string.contains("Sibling body"))
        precondition(editor.folds.count == 1 && button()?.toolTip == "Expand section")
        let parent = gutter("Parent")
        precondition(hover(parent)?.toolTip == "Collapse section")
        text.mouseDown(with: event(.leftMouseDown, at: parent))
        precondition(editor.folds.count == 2 && !text.string.contains("Nested") && text.string.contains("Peer"))
        precondition(hover(gutter("Show section")) == nil)
        hover(gutter("Parent"))!.performClick(nil)
        precondition(editor.folds.count == 1 && text.string.contains("Nested") && !text.string.contains("Child body"))
        hover(gutter("Nested"))!.performClick(nil)
        precondition(editor.folds.isEmpty && text.string.contains("Child body") && editor.source == note)
        precondition(!editor.undo.canUndo && hover(gutter("Sibling body")) == nil)
        editor.setLive(false)
        precondition(hover(gutter("Peer")) == nil)
        editor.fullWidth = true
        editor.setFrameSize(NSSize(width: 344, height: 580))
        let wrapped = "# Wrapped " + String(repeating: "long title ", count: 9) + "ending\nBody"
        editor.load(wrapped, path: "Wide.md", live: true)
        editor.layoutSubtreeIfNeeded()
        precondition(hover(gutter("Wrapped"))?.frame.minX == 0)
        precondition(gutter("ending").y > gutter("Wrapped").y && hover(gutter("ending")) == nil)
        editor.load("Title\n=====\n\nDetails", path: "Setext.md", live: true)
        precondition(hover(gutter("Title")) != nil)
        editor.load("Ordinary text", path: "Other.md", live: true)
        precondition(button() == nil)
        checkFocus()
    }

    private static func testHeadingTransitions() {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 720, height: 600))
        editor.layoutSubtreeIfNeeded()
        let text = editor.text
        let layout = text.layoutManager!
        func lastLine() -> NSRect {
            layout.ensureLayout(for: text.textContainer!)
            return layout.extraLineFragmentRect
        }
        for level in 1...6 {
            let heading = String(repeating: "#", count: level) + " Heading"
            editor.load(heading, path: "Test.md", live: true)
            editor.focus(NSRange(location: heading.units, length: 0))
            for _ in 0..<3 {
                text.insertText("\n", replacementRange: text.selectedRange())
                let before = lastLine()
                let typing = text.typingAttributes[.font] as? NSFont
                precondition(typing?.pointSize == editor.fontSize)
                editor.focus(editor.sourceSelection)
                let after = lastLine()
                precondition(before.height > 0 && abs(before.height - after.height) < 0.5)
                precondition(abs(before.minY - after.minY) < 0.5)
            }
            for _ in 0..<2 {
                text.deleteBackward(nil)
                let before = lastLine()
                editor.focus(editor.sourceSelection)
                precondition(abs(lastLine().height - before.height) < 0.5)
                precondition((text.typingAttributes[.font] as? NSFont)?.pointSize == editor.fontSize)
            }
        }
        checkFocus()
    }

    private static func testWorkspace() {
        let bounds = NSRect(x: 0, y: 0, width: 1300, height: 848)
        let workspace = WorkspaceView(frame: bounds)
        let split = WorkspaceSplit(workspace)
        workspace.split = split
        split.view.frame = bounds
        split.view.layoutSubtreeIfNeeded()
        let glass = split.sidebarGlass
        precondition(glass.style == .regular && glass.tintColor == nil)
        precondition(
            workspace.sidebar.superview === glass.content && workspace.sidebar.bounds.size == glass.bounds.size)
        precondition(glass.frame == split.files.viewController.view.bounds.insetBy(dx: 8, dy: 8))
        precondition(workspace.page.clipsToBounds && !workspace.editor.scroll.automaticallyAdjustsContentInsets)
        for top: CGFloat in [52, 88, 52] {
            workspace.additionalSafeAreaInsets = NSEdgeInsets(
                top: top, left: 0, bottom: 0, right: 0)
            split.view.layoutSubtreeIfNeeded()
            precondition(abs(workspace.page.frame.minY - top) <= 1)
            precondition(abs(workspace.page.bounds.height - (bounds.height - top)) <= 1)
            precondition(workspace.editor.scroll.frame == workspace.page.bounds)
            precondition(workspace.editor.scroll.contentView.bounds.minY == 0)
        }
        workspace.sidebarWidth = 310
        split.view.layoutSubtreeIfNeeded()
        precondition(abs(workspace.sidebar.bounds.width - 294) <= 1)
        workspace.sidebarVisible = false
        split.view.layoutSubtreeIfNeeded()
        precondition(split.files.isCollapsed && workspace.frame.width >= bounds.width - 1)
        workspace.sidebarVisible = true
        split.view.layoutSubtreeIfNeeded()
        precondition(!split.files.isCollapsed && workspace.sidebar.bounds.width >= 189)
        workspace.notice("Review this warning.")
        workspace.layoutSubtreeIfNeeded()
        let toast = workspace.subviews.compactMap { $0 as? Glass }.first!
        let label = toast.content.subviews.compactMap { $0 as? NSTextField }.first!
        precondition(abs(toast.content.bounds.midX - label.frame.midX) <= 0.5)
        precondition(abs(toast.content.bounds.midY - label.frame.midY) <= 0.5)
    }
}
