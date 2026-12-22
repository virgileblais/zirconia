import AppKit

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
        vault.searching.async {
            let begin = self.now
            let found = try? vault.search("zircon99999")
            let elapsed = self.now - begin
            DispatchQueue.main.async {
                self.trace("Find one indexed note during the session: \(self.ms(elapsed))")
                let correct =
                    found?.first?.name == "Card 99999.md"
                    && self.app.editor.source.contains(String(repeating: "a", count: 30))
                self.trace(correct ? "Correct search result and 30 consecutive edits" : "Failed to verify the result")
                self.finish(correct)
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
