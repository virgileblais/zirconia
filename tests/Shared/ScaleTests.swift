#if ZIRCONIA_STRESS && os(iOS) && targetEnvironment(simulator)
    import Foundation
    import Testing
    import ZirconiaCore
    import ZirconiaEditor
    import ZirconiaShared
    import ZirconiaStorage

    /// Opt in with make bench-ios. Use real files and the same coordinated path
    /// as a notebook picked in Files. Timings are measurements, not pass thresholds.
    @Suite("Large notebook on disk")
    struct ScaleTests {
        private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

        private func measure<T>(_ label: String, _ work: () throws -> T) rethrows -> T {
            let start = now
            let value = try work()
            print(String(format: "Zirconia benchmark %@ %.2f ms", label, (now - start) * 1000))
            return value
        }

        private func distribution(_ label: String, _ samples: [Double]) {
            let sorted = samples.sorted()
            print(
                String(
                    format: "Zirconia benchmark %@ (n=%d) median %.3f ms, p95 %.3f ms",
                    label, sorted.count, sorted[sorted.count / 2], sorted[(sorted.count * 95 - 1) / 100]))
        }

        @Test func hundredThousandNotes() async throws {
            let files = FileManager.default
            let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let notes = root.appendingPathComponent("Notebook")
            try files.createDirectory(at: notes, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: root) }
            let path = "Shelf 98/Light 98765.md"
            try measure("create 100,000 Markdown files") {
                for shelf in 0..<100 {
                    let dir = notes.appendingPathComponent("Shelf \(shelf)")
                    try files.createDirectory(at: dir, withIntermediateDirectories: false)
                    for index in 0..<1000 {
                        let id = 1000 * shelf + index
                        try autoreleasepool {
                            let note =
                                "# Light \(id)\n\n**Sample** AsterToken\(id) #optics\n\n- [ ] Review the spectrum.\n"
                            try Data(note.utf8).write(to: dir.appendingPathComponent("Light \(id).md"))
                        }
                    }
                }
            }
            let vault = try Vault(root: notes, cache: root, scope: FileScope(notes))
            let cold = try measure("initial scan") { try vault.scan() }
            try #require(cold.failed == 0 && cold.deferred == 0 && cold.total == 100_000)
            let warm = try measure("unchanged scan") { try vault.scan() }
            #expect(warm.failed == 0 && warm.total == cold.total)
            var tree = FolderTree()
            measure("reveal nested note") {
                tree.update(expanded: ["Shelf 98"], reveal: path) { try vault.entries(in: $0) }
            }
            #expect(tree.rows.contains { $0.id == path })
            #expect(tree.rows.count < 300)
            var search = [Double]()
            var open = [Double]()
            for index in 0..<60 {
                let id = 98_765 + index
                let start = now
                let hit = try vault.search("AsterToken\(id)", scope: .contents)
                search.append((now - start) * 1000)
                let file = try #require(hit.first?.path)
                #expect(file == "Shelf 98/Light \(id).md")
                let before = now
                let input = try OpenFile(url: vault.url(file))
                let buffer = NoteBuffer(input.decoded.content, markdown: true)
                open.append((now - before) * 1000)
                #expect(buffer.model.title == "Light \(id)")
            }
            distribution("indexed content lookup", search)
            distribution("read and prepare note", open)
            let file = try OpenFile(url: vault.url(path))
            let buffer = NoteBuffer(file.decoded.content, markdown: true)
            var edits = [Double]()
            for _ in 0..<300 {
                let start = now
                buffer.type(NSRange(location: buffer.source.units, length: 0), text: "w")
                edits.append((now - start) * 1000)
            }
            distribution("source insertion without UI layout", edits)
            buffer.finishParsing()
            let updated = buffer.source + "\n\nAfterRefreshToken"
            try measure("save and refresh one file") {
                try file.save(updated)
                try vault.refresh([path])
            }
            #expect(try vault.search("AfterRefreshToken", scope: .contents).map(\.path) == [path])
            #expect(try OpenFile(url: vault.url(path)).decoded.content == updated)
        }
    }
#endif
