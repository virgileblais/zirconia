import Foundation
import Testing
import ZirconiaCore
import ZirconiaShared
import ZirconiaStorage

struct ItemTests {
    @Test func moveCopyAndIdentity() async throws {
        try await Task.detached {
            let files = FileManager.default
            let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let notes = root.appendingPathComponent("Notes")
            try files.createDirectory(at: notes, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: root) }
            let vault = try Vault(root: notes, cache: root, scope: FileScope(notes))
            let items = NotebookItems(vault)
            let first = try items.newNote(in: "")
            let second = try items.newNote(in: "")
            #expect(second.path == "untitled-2.md")
            let folder = Entry(path: "Samples", directory: true)
            _ = try items.create(folder, contents: nil)
            let copy = try items.copy(second, into: "")
            #expect(copy.path == "untitled-2 2.md")
            let move = FileMove(item: first, destination: "Samples/Topic.md")
            let targets = try items.preflight([move])
            try items.move(move, matching: targets[0])
            #expect(try Data(contentsOf: vault.url(move.destination)) == Data("# ".utf8))
            #expect(throws: (any Error).self) { try items.copy(folder, into: "Samples") }
            #expect(throws: (any Error).self) {
                try items.preflight([FileMove(item: second, destination: move.destination)])
            }
            #expect(throws: (any Error).self) { try items.create(Entry(path: "../Outside.md"), contents: Data()) }
            let draft = FileMove(item: second, destination: "Final.md")
            let original = try items.preflight([draft])[0]
            try Data("New file".utf8).write(to: vault.url(second.path), options: .atomic)
            #expect(throws: StorageIssue.conflict) { try items.move(draft, matching: original) }
            #expect(throws: StorageIssue.conflict) { try items.trash(original) }
            #expect(try Data(contentsOf: vault.url(second.path)) == Data("New file".utf8))
        }.value
    }
}
