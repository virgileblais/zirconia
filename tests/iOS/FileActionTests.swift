import UIKit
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
