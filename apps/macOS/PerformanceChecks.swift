import AppKit
import ZirconiaCore
import ZirconiaStorage

final class PerformanceTrace {
    static let enabled = CommandLine.arguments.contains("--stress-test")
    private var time = enabled ? ProcessInfo.processInfo.systemUptime : 0
    func mark(_ step: String) {
        if !Self.enabled { return }
        let next = ProcessInfo.processInfo.systemUptime
        let duration = next - time
        if duration > 0.003 {
            print(String(format: "%9.2f ms  ", duration * 1000) + step)
            fflush(stdout)
        }
        time = next
    }
}

/// Optional whole-app benchmark. This exercises AppKit's real outline, text
/// input and asynchronous reads while Rust discovers the rest of the folder.
final class PerformanceChecks {
    private let app: Workspace
    private let output: URL
    private let total = 100_000
    private var report = ""
    private var timer: DispatchSourceTimer?
    private var previous = 0.0, start = 0.0
    private var ticks = [Double]()
    private var typing = [Double]()
    private var opened = false
    private var finalizing = false
    private let clock = { ProcessInfo.processInfo.systemUptime }
    private var now: Double { clock() }
    private func ms(_ t: Double) -> String { String(format: "%.2f ms", 1000 * t) }
    private func trace(_ s: String) {
        print(s)
        fflush(stdout)
        report += s + "\n"
    }

    init(_ app: Workspace, output: URL) {
        self.app = app
        self.output = output
    }
    func run() {
        guard let scratch = app.scratch else { exit(2) }
        let dir = scratch.appendingPathComponent("Hundred Thousand")
        app.window.setFrameOrigin(NSPoint(x: -6000, y: 50))
        app.window.orderFront(nil)
        app.view.layoutSubtreeIfNeeded()
        trace("Generating \(total.formatted()) temporary notes…")
        let count = total
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for i in 1..<count {
                    // A skewed layout: 25,000 files in one directory, others
                    // distributed among 300 subfolders.
                    let url = i < 25000 ? dir : dir.appendingPathComponent("Set \(i/250)")
                    if i >= 25000 && i % 250 == 0 {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                    }
                    let file = url.appendingPathComponent("Card \(i).md")
                    let source =
                        "# Card \(i)\n\nA measurement of atmospheric scattering and an observation labeled zircon\(i).\n\nSee [[Card \(i-1)]].\n"
                    try Data(source.utf8).write(to: file, options: .withoutOverwriting)
                }
                let note =
                    "# Stress test\n\n"
                    + String(
                        repeating: "One **strong** word, a [[Card 10|link]] and ==green:a highlight==.\n\n", count: 500)
                try Data(note.utf8).write(to: dir.appendingPathComponent("Home.md"), options: .withoutOverwriting)
                DispatchQueue.main.async { self.begin(dir) }
            } catch {
                DispatchQueue.main.async {
                    self.trace(error.localizedDescription)
                    self.finish(false)
                }
            }
        }
    }
    private func begin(_ dir: URL) {
        app.didLoad = {
            self.app.didLoad = nil
            self.opened = true
            self.trace("Open formatted 500-paragraph note: \(self.ms(self.now - self.start))")
            self.app.editor.focus(NSRange(location: 16, length: 0))
            self.typeLetter()
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        previous = now
        timer.resume()
        start = now
        if !app.use(dir, path: "Home.md") { finish(false) }
    }
    private func typeLetter() {
        guard typing.count < 30, !finalizing else { return }
        let editor = app.editor
        let begin = now
        editor.text.insertText("a", replacementRange: editor.text.selectedRange())
        typing.append(now - begin)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { self.typeLetter() }
    }
    private var outlineReady = false
    private func tick() {
        let t = now
        if t - previous > 0.06 { trace("UI timer gap at \(ms(t-start)): \(ms(t-previous))") }
        ticks.append(t - previous)
        previous = t
        if !outlineReady && app.nav.displayedFileCount >= 25000 {
            outlineReady = true
            trace("Root outline (25,300 items): \(ms(t-start))")
        }
        if t - start > 180 {
            trace("Timeout")
            finish(false)
        }
        guard !finalizing, opened, outlineReady, let vault = app.vault, let status = try? vault.status(),
            !status.busy && status.total == total && typing.count == 30
        else { return }
        finalizing = true
        trace("Index ready: \(ms(t-start)), \(status.failed) unreadable")
        let input = typing.sorted()
        trace("Text input (30 edits): median \(ms(input[15])), maximum \(ms(input.last!))")
        let sorted = ticks.sorted()
        trace("16 ms main-loop timer: p95 \(ms(sorted[Int(Double(sorted.count)*0.95)])), worst \(ms(sorted.last!))")
        vault.searching.addOperation {
            let begin = self.now
            let found = try? vault.search("zircon99999")
            let elapsed = self.now - begin
            DispatchQueue.main.async {
                self.trace("Find one indexed note during the session: \(self.ms(elapsed))")
                let correct =
                    found?.first?.name == "Card 99999.md"
                    && self.app.editor.source.contains(String(repeating: "a", count: 30))
                self.trace(correct ? "Correct search result and 30 consecutive edits" : "Failed to verify the result")
                guard correct, self.app.flush() else { self.finish(false) }
                self.switchNotes(in: vault)
            }
        }
    }
    private var switches = [Double]()
    private var selections = [Double]()
    private func switchNotes(in vault: Vault) {
        if switches.count == 30 {
            let ordered = switches.sorted()
            trace("30 note switches: median \(ms(ordered[15])), p95 \(ms(ordered[28])), worst \(ms(ordered[29]))")
            let selected = selections.sorted()
            trace(
                "Note and sidebar both ready: median \(ms(selected[15])), p95 \(ms(selected[28])), worst \(ms(selected[29]))"
            )
            trace("Kept the previous text and selection stable during all 30 reads")
            checkFolderPreview(in: vault)
            return
        }
        // Alternate between distant root rows and a new nested directory.
        let i = switches.count
        let number = i.isMultiple(of: 2) ? 1 + (i * 9029) % 24999 : total - 1 - (i * 1217)
        let path = (number < 25000 ? "" : "Set \(number/250)/") + "Card \(number).md"
        let prior = app.editor.sourceSelection
        let text = app.editor.text.string
        let begin = now
        app.didLoad = {
            self.app.didLoad = nil
            guard
                self.app.loaded && self.app.current == path && self.app.editor.source.contains("zircon\(number).")
                    && self.app.editor.text.isEditable && self.app.editor.path == path
            else {
                self.trace("Wrong file or missing editor after switch \(i)")
                self.finish(false)
            }
            self.switches.append(self.now - begin)
            func awaitRow() {
                if self.app.nav.currentRowSelected {
                    self.selections.append(self.now - begin)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.switchNotes(in: vault) }
                } else if self.now - begin > 2 {
                    self.trace("Sidebar failed to follow the opened file")
                    self.finish(false)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) { awaitRow() }
                }
            }
            awaitRow()
        }
        app.open(path)
        guard
            !app.loaded && !app.editor.isHidden && !app.editor.text.isEditable && app.editor.text.string == text
                && app.editor.sourceSelection == prior
        else {
            trace("Transient change to text or selection during switch \(i)")
            finish(false)
        }
    }
    private func checkFolderPreview(in vault: Vault) {
        vault.searching.addOperation {
            let query = FolderQuery(
                search: TextQuery(pattern: #"\bzircon(99999)\b"#, mode: .regex),
                replacement: "sample$1", include: "**/*.md", exclude: "")
            let begin = self.now
            let result = Result { try query.preview(in: vault, progress: Progress()) }
            let elapsed = self.now - begin
            DispatchQueue.main.async {
                do {
                    let preview = try result.get()
                    self.trace("Folder regex preview, including reconciliation: \(self.ms(elapsed))")
                    guard preview.issues.isEmpty, preview.files.count == 1, let match = preview.files.first,
                        match.path == "Set 399/Card 99999.md", match.revised.contains("sample99999."),
                        try String(contentsOf: match.file.url, encoding: .utf8) == match.original
                    else { throw AppError("Unexpected preview or disk change") }
                    self.trace("Correct captures and file scope. Preview left the file untouched.")
                    self.finish(true)
                } catch {
                    self.trace(error.localizedDescription)
                    self.finish(false)
                }
            }
        }
    }
    private func finish(_ success: Bool) -> Never {
        timer?.cancel()
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? report.write(to: output.appendingPathComponent("performance.txt"), atomically: true, encoding: .utf8)
        _ = app.manager.prepareToQuit()
        app.window.orderOut(nil)
        if let scratch = app.scratch { try? FileManager.default.removeItem(at: scratch) }
        exit(success ? 0 : 1)
    }
}
