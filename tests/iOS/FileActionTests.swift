import UIKit
import UniformTypeIdentifiers
import XCTest
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

@testable import ZirconiaIOS

@MainActor
final class FileActionTests: XCTestCase {
    private var space: Workspace!
    private var vault: Vault!

    private func ready<T>(_ value: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if let result = value() { return result }
            try await Task.sleep(for: .milliseconds(35))
        }
        return try XCTUnwrap(value())
    }

    override func setUp() async throws {
        #if !targetEnvironment(simulator)
            throw XCTSkip("Use the disposable simulator notebook.")
        #endif
        continueAfterFailure = false
        let id = try XCTUnwrap(ProcessInfo.processInfo.environment["ZIRCONIA_TEST_NOTEBOOK"])
        space = try await ready {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .compactMap { CommandView.windows.object(forKey: $0)?.workspace }.first
        }
        let tab = try await ready { space.booting ? nil : space.active }
        XCTAssertTrue(tab.book.local)
        XCTAssertEqual(tab.book.scope.url.deletingLastPathComponent().lastPathComponent, id)
        vault = try XCTUnwrap(tab.book.vault)
    }

    func testFolderHoverStartsAgainAfterMovementAndCancelsOnExit() async throws {
        let hover = FolderHover()
        var opened = 0
        func drag(_ x: CGFloat) {
            hover.track(at: CGPoint(x: x, y: 10), reduceMotion: true) { opened += 1 }
        }
        drag(1)
        drag(4)
        XCTAssertEqual(hover.origin?.x, 1)
        drag(7)
        XCTAssertEqual(hover.origin?.x, 7)
        hover.cancel()
        XCTAssertNil(hover.origin)
        drag(9)
        let start = ContinuousClock.now
        _ = try await ready { opened > 0 ? opened : nil }
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(950))
        XCTAssertFalse(hover.dim)
        XCTAssertEqual(opened, 1)
        hover.cancel()
    }

    func testDragPublishesOneFilePerSelectedRoot() async throws {
        let items = NotebookItems(vault)
        let folder = Entry(path: "Group-" + UUID().uuidString, directory: true)
        _ = try items.create(folder, contents: nil)
        let nested = try items.newNote(in: folder.path)
        let note = try items.newNote(in: "")
        let files = space.files
        files.clear()
        defer { files.clear() }
        for item in [note, nested, folder] { files.select(item) }
        let providers = files.dragProviders(note, in: vault)
        XCTAssertEqual(Set(providers.compactMap(\.suggestedName)), [note.name, folder.name])
        XCTAssertEqual(providers.count, 2)
        for provider in providers {
            XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(ItemActions.localType))
            let type = try XCTUnwrap(provider.registeredTypeIdentifiers.first { $0 != ItemActions.localType })
            let contents: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, _, _ in
                    let source = type == UTType.folder.identifier ? url?.appendingPathComponent(nested.name) : url
                    continuation.resume(returning: source.flatMap { try? Data(contentsOf: $0) })
                }
            }
            XCTAssertEqual(contents, Data("# ".utf8))
        }
        var received: [String]?
        XCTAssertTrue(files.receiveLocal(providers) { group in received = group.items.map(\.path) })
        let paths = try await ready { received }
        XCTAssertEqual(Set(paths), [note.path, folder.path])
    }

    func testDuplicateSelectionIncludesUnsavedTextOnce() async throws {
        let name = UUID().uuidString
        let parent = Entry(path: name, directory: true)
        let inside = Entry(path: name + "/Preview.md")
        let outside = Entry(path: name + ".md")
        let items = NotebookItems(vault)
        _ = try items.create(parent, contents: nil)
        _ = try items.create(inside, contents: Data("# Preview\n".utf8))
        _ = try items.create(outside, contents: Data("# Second".utf8))
        let tab = try XCTUnwrap(space.active)
        await tab.open(inside.path)
        let buffer = try XCTUnwrap(tab.buffer)
        buffer.replace(NSRange(location: 10, length: 0), with: "Latest", reveal: false)
        XCTAssertTrue(tab.dirty)
        let original = space.files.clipboard?.token
        await space.duplicateFiles([inside, parent, outside])
        XCTAssertNil(space.error)
        XCTAssertFalse(tab.dirty)
        XCTAssertEqual(tab.path, inside.path)
        XCTAssertEqual(space.files.clipboard?.token, original)
        XCTAssertEqual(try Data(contentsOf: vault.url(name + " copy/Preview.md")), Data("# Preview\nLatest".utf8))
        XCTAssertEqual(try Data(contentsOf: vault.url(name + " copy.md")), Data("# Second".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.url(name + "/Preview copy.md").path))
    }
}
