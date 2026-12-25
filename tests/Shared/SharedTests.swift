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
}
