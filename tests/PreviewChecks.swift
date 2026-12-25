import AVKit
import AppKit
import MetalKit
import ZirconiaCore
import ZirconiaShared

/// Use only local test files. The test process cannot activate, and synthetic
/// scroll events go straight to the view under test without being posted.
@main @MainActor struct PreviewChecks {
    static func main() throws {
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        precondition(app.activationPolicy() == .prohibited, "The renderer harness must run in the background")
        try diagrams()
        try images()
        try models()
        try videos()
        precondition(!app.isRunning && !app.isActive && !app.windows.contains(where: \.isVisible))
        print("Offline preview checks passed")
    }

    private static func wait(_ message: String, until ready: () -> Bool) throws {
        let limit = Date().addingTimeInterval(16)
        while !ready() && limit.timeIntervalSinceNow > 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.015))
        }
        if !ready() { throw AppError(message) }
    }

    private static func wheel(_ delta: Int32, shift: Bool = false) -> NSEvent {
        let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: shift ? 0 : delta,
            wheel2: shift ? delta : 0, wheel3: 0)!
        event.flags = shift ? .maskShift : []
        return NSEvent(cgEvent: event)!
    }

    private static func diagrams() throws {
        let editor = SourceEditor(frame: NSRect(x: 0, y: 0, width: 700, height: 540))
        editor.makeBlock = { block, _ in block.kind == "mermaid" ? DiagramWidget(block: block) : nil }
        editor.layoutSubtreeIfNeeded()
        let original = "flowchart LR\n    A[Observe] --> B[Record]"
        editor.load("~~~~mermaid\n\(original)\n~~~~\n\nNotes", path: "Plan.md", live: true)
        func render() throws -> DiagramWidget {
            guard let diagram = editor.blockView(at: 0) as? DiagramWidget else { throw AppError("Missing diagram") }
            diagram.updateVisibility(nearby: diagram.frame, retained: diagram.frame)
            try wait("Mermaid render timed out") { diagram.preview.rendered || diagram.preview.failure != nil }
            return diagram
        }
        let first = try render()
        guard first.preview.rendered else { throw AppError(first.preview.failure ?? "Mermaid failed") }
        precondition(first.accessibilityPerformPress() && editor.text.string.contains(original))
        let new = "sequenceDiagram\n    Reader->>Writer: A question"
        editor.replace(editor.source.ns.range(of: original), with: new)
        editor.focus(editor.source.ns.range(of: "Notes"))
        let edited = try render()
        precondition(edited.preview.rendered && first.preview.naturalSize != edited.preview.naturalSize)
        editor.replace(editor.source.ns.range(of: new), with: "broken diagram")
        editor.focus(editor.source.ns.range(of: "Notes"))
        let broken = try render()
        precondition(broken.preview.failure != nil && broken.accessibilityPerformPress())
        editor.replace(editor.source.ns.range(of: "broken diagram"), with: original)
        editor.focus(editor.source.ns.range(of: "Notes"))
        let repaired = try render()
        precondition(repaired.preview.rendered && repaired.preview.failure == nil)
        print("Rendered, edited and repaired inline Mermaid diagrams offline")
    }

    private static func images() throws {
        let image = URL(fileURLWithPath: "tests/Notebook/Attachments/Dispersion.svg")
        for compact in [false, true] {
            let preview = FilePreview(url: image, target: MediaTarget(image.lastPathComponent), compact: compact)
            try wait("Cannot preview the SVG") { preview.content is ImageViewport }
            let viewport = preview.content as! ImageViewport
            for size in [NSSize(width: 320, height: 700), NSSize(width: 1080, height: 280)] {
                preview.setFrameSize(size)
                preview.layoutSubtreeIfNeeded()
                let fitted = viewport.documentView!.frame.size
                precondition(fitted.width > 0 && fitted.width <= size.width + 1 && fitted.height <= size.height + 1)
                precondition(abs(fitted.width / fitted.height - (1500.0 / 440)) < 0.02)
                viewport.scrollWheel(with: wheel(1, shift: true))
                precondition(viewport.zoomFactor > 1)
                viewport.scrollWheel(with: wheel(-1, shift: true))
                precondition(abs(viewport.zoomFactor - 1) < 0.001)
                viewport.zoom(0)
            }
        }
        print("Fitted and zoomed standalone and embedded SVG images")
    }

    private static func models() throws {
        let view = try ModelView(url: URL(fileURLWithPath: "tests/Notebook/Attachments/Prism.obj"))
        view.setFrameSize(NSSize(width: 520, height: 420))
        view.layoutSubtreeIfNeeded()
        let canvas = view.canvas
        var result: Result<Void, Error>?
        canvas.loaded = { result = $0 }
        try wait("Metal could not load the model") { result != nil }
        try result!.get()
        let cube = view.subviews.compactMap { $0 as? ViewCube }.first!
        let home = view.subviews.compactMap { $0 as? ActionButton }.first { $0.toolTip == "Home view" }!
        precondition(!cube.isHidden && view.bounds.contains(cube.frame) && !home.frame.intersects(cube.frame))
        let start = canvas.camera
        canvas.scrollWheel(with: wheel(1))
        precondition(canvas.camera.scale > start.scale)
        canvas.scrollWheel(with: wheel(-1))
        precondition(abs(canvas.camera.scale - start.scale) < 0.0001)
        canvas.align(.front)
        canvas.zoom(by: 2, at: NSPoint(x: 10, y: 20))
        precondition(canvas.camera.rotation.vector != start.rotation.vector && canvas.camera.pan != .zero)
        home.run?()
        precondition(canvas.camera.rotation.vector == start.rotation.vector && canvas.camera.scale == start.scale)
        precondition(canvas.camera.pan == .zero)
        print("Compiled Metal shaders, loaded an OBJ and checked wheel zoom and ViewCube Home")
    }

    private static func videos() throws {
        for (name, size) in [
            ("320x180", NSSize(width: 320, height: 180)), ("180x320", NSSize(width: 180, height: 320)),
        ] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "mp4") else {
                print("No video fixture. Install ffmpeg to include AVKit checks.")
                return
            }
            for compact in [false, true] {
                let preview = FilePreview(url: url, target: MediaTarget(url.lastPathComponent), compact: compact)
                var measured: NSSize?
                preview.onSize = { measured = $0 }
                try wait("Missing video presentation size for " + name) { measured != nil }
                precondition(measured == size)
                let playback = preview.content as! PlaybackView
                let player = playback.subviews.compactMap { $0 as? AVPlayerView }.first!
                precondition(player.videoGravity == .resizeAspect && playback.player.rate == 0)
                for frame in [NSSize(width: 680, height: 340), NSSize(width: 340, height: 680)] {
                    preview.setFrameSize(frame)
                    preview.layoutSubtreeIfNeeded()
                    precondition(player.frame == preview.bounds)
                }
            }
        }
        print("Checked AVKit aspect fit for portrait and landscape video in both preview modes")
    }
}
