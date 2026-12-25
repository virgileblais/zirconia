import Foundation
import Testing
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

@Suite("Shared note workflows")
struct SharedTests {
    @Test func liveSelectionUsesSourceCoordinates() throws {
        let text = "---\ntags: [optics, colour]\n---\n# Prism\n\n💎 **café**"
        let input = PreparedSource(text, markdown: true)
        let field = try #require(input.model.fields.first)
        #expect(FrontmatterItem(field, header: text.ns).value == "#optics  #colour")
        let live = Projection(source: text, model: input.model, live: true, active: nil, folded: [])
        #expect(!live.display.contains("tags:"))
        let visible = live.display.ns.range(of: "café")
        let selection = live.rawRange(visible)
        #expect(text.slice(selection) == "café")
        #expect(live.visibleRange(selection) == visible)
        #expect(text.slice(input.model.includingFormatting(selection)) == "**café**")
        let link = NoteAnchor.link(
            path: "A#B.md", source: text, selection: selection, model: input.model, positions: input.lines)
        let target = try #require(Markdown.parse(link).links.first?.target)
        #expect(NoteAnchor(MediaTarget(target).fragment).locate(in: text, model: input.model) == selection)
    }

    @Test func largeNoteRetainsItsSource() {
        let text = "# Heading\n" + String(repeating: "💎", count: PreparedSource.liveLimit / 4)
        let input = PreparedSource(text, markdown: true)
        #expect(input.large)
        #expect(input.model.spans.isEmpty)
        #expect(input.lines.position(text.units).line == 2)
        #expect(Projection(source: text, model: input.model, live: false, active: nil, folded: []).display == text)
    }

    @Test func coordinatedSaveAndIndexRefresh() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notes = root.appendingPathComponent("Notes")
        try files.createDirectory(at: notes, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let url = notes.appendingPathComponent("Prism.md")
        try Data("Blue\r\n".utf8).write(to: url)
        let bookmark = try FileScope(notes).bookmark()
        let scope = try FileScope(bookmark: bookmark)
        let vault = try Vault(root: notes, cache: root, scope: scope)
        #expect(try vault.entries(in: "").map(\.name) == ["Prism.md"])
        // Follow the application's background indexing path.
        let index: IndexState = try await withCheckedThrowingContinuation { continuation in
            vault.indexing.async { continuation.resume(with: Result { try vault.scan() }) }
        }
        #expect(index.failed == 0)
        #expect(try vault.search("Blue", scope: .contents).first?.path == "Prism.md")
        let file = try OpenFile(url: url)
        try file.save("Indigo\n")
        #expect(try Data(contentsOf: url) == Data("Indigo\r\n".utf8))
        try vault.refresh(["Prism.md"])
        #expect(try vault.search("Indigo", scope: .contents).first?.path == "Prism.md")
        #expect(try vault.search("Blue", scope: .contents).isEmpty)
        try Data("External change".utf8).write(to: url, options: .atomic)
        #expect(throws: StorageIssue.conflict) { try file.save("Stale\n") }
        #expect(try Data(contentsOf: url) == Data("External change".utf8))
    }

    @Test func selectiveFolderReplacementIsReversibleAndConflictAware() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notes = root.appendingPathComponent("Notes")
        try files.createDirectory(at: notes, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let vault = try Vault(root: notes, cache: root, scope: FileScope(notes))
        for file in ["A.md", "B.md", "C.md", "D.txt"] {
            try Data("Draft 12\r\n".utf8).write(to: vault.url(file))
        }
        let request = FolderQuery(
            search: TextQuery(pattern: "draft (\\d+)", mode: .regex),
            replacement: "Review $1", include: "*.md", exclude: "C.md")
        let preview = try await Task.detached {
            try request.preview(in: vault, progress: Progress(totalUnitCount: 0))
        }.value
        #expect(Set(preview.files.map(\.path)) == ["A.md", "B.md"])
        let changed = Data("Outside edit".utf8)
        try changed.write(to: vault.url("B.md"), options: .atomic)
        let saved = FolderPreview.write(
            preview.files, in: vault, undo: false, busy: [], progress: Progress(totalUnitCount: 0))
        #expect(saved.files.map(\.path) == ["A.md"])
        #expect(saved.issues.count == 1)
        #expect(try Data(contentsOf: vault.url("A.md")) == Data("Review 12\r\n".utf8))
        #expect(try Data(contentsOf: vault.url("B.md")) == changed)
        let undone = FolderPreview.write(
            saved.files, in: vault, undo: true, busy: [], progress: Progress(totalUnitCount: 0))
        #expect(undone.issues.isEmpty)
        #expect(try Data(contentsOf: vault.url("A.md")) == Data("Draft 12\r\n".utf8))
    }

    @Test func embedMarkupPreservesCaptionsAndPlayback() throws {
        func read(_ text: String) throws -> EmbedMarkup {
            let block = try #require(Markdown.parse(text).blocks.first)
            return EmbedMarkup(block: block, original: text)
        }
        let original = try read("![A sample|210](path/a%20b.jpg \"Title\")")
        #expect(original.block.embedCaption == "A sample")
        #expect(try read("![[/Blue.png|Prism|540x200]]").block.embedCaption == "Prism")
        #expect(try read("![[/Blue.png|540]]").block.embedCaption == nil)
        #expect(try read("![[/Blue.png]]").block.embedCaption == nil)
        #expect(try read("![](path/a.jpg)").block.embedCaption == nil)
        #expect(original.resized(width: 333, height: 216) == "![A sample|333x216](path/a%20b.jpg \"Title\")")
        let movie = try read("![[/Video.m4v#t=1:02,90|480]]")
        #expect(movie.resized(width: 0, height: 0) == "![[/Video.m4v#t=1:02,90]]")
        let clip = try movie.clippedTarget(start: "0:30", end: "1:15")
        #expect(movie.resized(width: 390, height: 260, destination: clip) == "![[/Video.m4v#t=30.0,75.0|390x260]]")
        #expect(throws: AppError.self) { try movie.clippedTarget(start: "32", end: "24") }
        #expect(throws: AppError.self) { try movie.clippedTarget(start: "x", end: "") }
        #expect(try read("![[/Blue.png|Prism|540]]").resized(width: 330, height: 0) == "![[/Blue.png|Prism|330]]")
    }
}
