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

    @Test func duplicateBesideOriginal() async throws {
        try await Task.detached {
            let files = FileManager.default
            let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let notes = root.appendingPathComponent("Notes")
            try files.createDirectory(at: notes, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: root) }
            let vault = try Vault(root: notes, cache: root, scope: FileScope(notes))
            let items = NotebookItems(vault)
            let folder = Entry(path: "Ideas.2026", directory: true)
            let original = Entry(path: "Ideas.2026/Sea.glass.md")
            let source = Data("# Ocean\n\nBlue".utf8)
            _ = try items.create(folder, contents: nil)
            let first = try items.create(original, contents: source)
            let duplicate = try items.duplicate(original, matching: first)
            #expect(duplicate.path == "Ideas.2026/Sea.glass copy.md")
            #expect(try items.duplicate(original).path == "Ideas.2026/Sea.glass copy 2.md")
            #expect(try items.duplicate(folder).path == "Ideas.2026 copy")
            #expect(try Data(contentsOf: vault.url("Ideas.2026 copy/Sea.glass.md")) == source)
            try Data("replacement".utf8).write(to: vault.url(original.path), options: .atomic)
            #expect(throws: StorageIssue.conflict) { try items.duplicate(original, matching: first) }
            #expect(try Data(contentsOf: vault.url(duplicate.path)) == source)
            #expect(!files.fileExists(atPath: vault.url("Ideas.2026/Sea.glass copy 3.md").path))
        }.value
    }

    @Test func unsupportedTrashKeepsRestorableCopies() async throws {
        try await Task.detached {
            let files = FileManager.default
            let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let notes = root.appendingPathComponent("Notes")
            try files.createDirectory(at: notes, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: root) }
            let vault = try Vault(root: notes, cache: root, scope: FileScope(notes))
            let items = NotebookItems(vault)
            let directory = Entry(path: "Folder", directory: true)
            _ = try items.create(directory, contents: nil)
            let note = try items.newNote(in: "Folder")
            let target = try #require(FileTarget(note, in: vault))
            try items.recoverable(target)
            let trash = try items.recentlyRemoved()
            #expect(trash.count == 1)
            let item = try #require(trash.first)
            #expect(item.original == note.path)
            #expect(try vault.entries(in: "").map(\.name) == ["Folder"])
            #expect(try items.restore(item) == note.path)
            #expect(try items.recentlyRemoved().isEmpty)
            #expect(try Data(contentsOf: vault.url(note.path)) == Data("# ".utf8))
            let folder = try #require(FileTarget(directory, in: vault))
            try items.recoverable(folder)
            let old = try #require(items.recentlyRemoved().first)
            _ = try items.create(directory, contents: nil)
            #expect(throws: (any Error).self) { try items.restore(old) }
            #expect(try items.recentlyRemoved().count == 1)
        }.value
    }
}
