import Foundation
import Testing
import ZirconiaCore

struct FolderTreeTests {
    @Test func revealInWideDirectoriesAndPageWithoutRereading() {
        var tree = FolderTree(pageSize: 180)
        let entries = (0..<100_000).map { Entry(path: "Note \($0).md") }
        var reads = 0
        func load(_ path: String) -> [Entry] {
            reads += 1
            return entries
        }
        tree.update(expanded: [], load: load)
        #expect(tree.rows.count == 181)
        tree.update(expanded: [], more: "", load: load)
        #expect(tree.rows.count == 361)
        tree.update(expanded: [], reveal: "Note 90000.md", load: load)
        #expect(tree.rows.count == 182)
        #expect(tree.rows.contains { $0.id == "Note 90000.md" })
        tree.update(expanded: [], previous: "", load: load)
        #expect(tree.rows.count == 362)
        #expect(reads == 1)
        tree.update(expanded: [], invalidate: [""]) { _ in [Entry(path: "Only.md")] }
        #expect(tree.rows.map(\.id) == ["Only.md"])
    }

    @Test func expandAndSelectInVisualOrder() {
        var tree = FolderTree(pageSize: 2)
        var reads = [String: Int]()
        func load(_ path: String) -> [Entry] {
            reads[path, default: 0] += 1
            switch path {
            case "": return [Entry(path: "A", directory: true), Entry(path: "B.md")]
            case "A": return [Entry(path: "A/C", directory: true), Entry(path: "A/Note.md")]
            default: return [Entry(path: "A/C/One.md")]
            }
        }
        tree.update(expanded: ["A"], load: load)
        tree.update(expanded: ["A", "A/C"], load: load)
        #expect(tree.rows.map(\.depth) == [0, 1, 2, 1, 0])
        #expect(tree.range(from: "B.md", through: "A/C").map(\.path) == ["A/C", "A/C/One.md", "A/Note.md", "B.md"])
        #expect(reads == ["": 1, "A": 1, "A/C": 1])
        tree.update(expanded: ["A", "A/C"], invalidate: ["A"], load: load)
        #expect(reads == ["": 1, "A": 2, "A/C": 1])
        tree.update(expanded: [], load: load)
        #expect(tree.rows.count == 2)
    }
}
