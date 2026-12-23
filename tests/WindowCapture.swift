import AppKit
import ScreenCaptureKit

// Only built into the debug test runner. Capture just our own synthetic window,
// so WindowServer draws the backdrop, glass, title bar and controls together.
extension Verification {
    // Explicit opt-in for the short documentation run via Launch Services.
    // Normal checks and "make screenshots" never take focus.
    static var capturingActiveWindow: Bool {
        let args = CommandLine.arguments
        return args.dropFirst().first == "--self-test" && args.contains("--glass") && args.contains("--active")
    }

    func captureWindows() {
        Task { @MainActor in
            do {
                if Self.capturingActiveWindow { app.window.makeKeyAndOrderFront(nil) }
                try await captureWindow("window-light")
                if Self.capturingActiveWindow {
                    check(NSApp.isActive && app.window.isKeyWindow, "Capture the frontmost test window")
                }
                if let block = app.editor.model.blocks.first(where: { $0.kind == "embed" }),
                    let widget = app.editor.blockView(at: block.start) as? EmbedWidget
                {
                    widget.hovered = true
                    try await captureWindow("window-attachment")
                    widget.hovered = false
                }
                app.window.appearance = NSAppearance(named: .darkAqua)
                try await captureWindow("window-dark")
                app.window.appearance = NSAppearance(named: .aqua)
                if !Self.capturingActiveWindow { try await captureNarrowLayouts() }
                app.window.setContentSize(NSSize(width: 1300, height: 760))
                let scroll = app.editor.scroll
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 210))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await captureWindow("window-scroll")
                app.view.openFind(replace: true)
                try await captureWindow("window-find")
                if !Self.capturingActiveWindow {
                    app.view.find.field.stringValue = "path"
                    app.view.find.refresh()
                    try await captureWindow("window-match")
                    app.window.setContentSize(NSSize(width: 780, height: 600))
                    app.view.sidebarWidth = 310
                    try await captureWindow("window-narrow-find")
                }
                app.view.closeFind()
                if !Self.capturingActiveWindow { try await captureWindow("window-dismissed") }
                app.view.sidebarWidth = 248
                app.window.setContentSize(NSSize(width: 1300, height: 848))
                app.nav.beginSearch("light")
                try await captureWindow("window-search")
                app.nav.endSearch(restoreFocus: false)
                try await captureSheets()
                if !Self.capturingActiveWindow { try await captureMedia() }
            } catch {
                check(false, "Capture the test window — \(error.localizedDescription)")
            }
            finish()
        }
    }

    @MainActor private func captureNarrowLayouts() async throws {
        app.window.setContentSize(NSSize(width: 780, height: 600))
        try await captureWindow("window-compact")
        app.toggleSidebar()
        try await captureWindow("window-full")
        check(
            app.view.split?.files.isCollapsed == true && app.view.bounds.width >= 779,
            "Return the full window width to the editor")
        app.toggleSidebar()
        app.view.sidebarWidth = 310
        try await captureWindow("window-min")
        check(
            abs(app.nav.bounds.width - 310) <= 1 && app.view.bounds.width >= 469,
            "Respect the sidebar divider and minimum document width")
        app.view.sidebarWidth = 248
    }

    @MainActor private func captureMedia() async throws {
        let audioClip = directory.appendingPathComponent("fixtures/clip.m4a")
        guard FileManager.default.fileExists(atPath: audioClip.path) else { return }
        try FileManager.default.copyItem(at: audioClip, to: app.fixture.appendingPathComponent("Refraction.m4a"))
        let note = """
            # Lab recordings

            ![[Refraction.m4a#t=31,47|480]]

            ![[Refraction.m4a|290]]

            ![[Refraction.m4a|170]]

            ![[/Attachments/Prism.obj|480x215]]
            """
        try note.write(to: app.fixture.appendingPathComponent("Lab recordings.md"), atomically: true, encoding: .utf8)
        app.open("Lab recordings.md")
        try await Task.sleep(for: .milliseconds(750))
        try await captureWindow("window-media")
        let clip = app.editor.scroll.contentView
        let bottom = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: clip.bounds.height)).origin
        check(abs(bottom.y - clip.bounds.minY) < 1, "Avoid empty scrolling below a short embedded note")
        let embeds = app.editor.model.blocks.compactMap { app.editor.blockView(at: $0.start) as? EmbedWidget }
        check(embeds.count == 4, "Open the temporary media note")
        for embed in embeds { embed.hovered = true }
        try await captureWindow("window-media-controls")
        for embed in embeds.prefix(3) {
            let overlays = embed.subviews.compactMap { $0 as? NSButton }
            let player = embed.preview?.content as? PlaybackView
            let surface = player?.subviews.compactMap { $0 as? Glass }.first
            let controls = surface?.content.subviews.filter { $0 is NSButton || $0 is NSSlider } ?? []
            check(
                controls.count == 3 && overlays.count == 2
                    && overlays.allSatisfy { button in
                        !controls.contains { button.frame.intersects($0.convert($0.bounds, to: embed)) }
                    },
                "Keep the scrubber and timestamp link clear at \(Int(embed.bounds.width)) points")
        }
    }

    @MainActor private func captureSheets() async throws {
        app.quickOpen()
        guard let quick = app.window.attachedSheet else { throw AppError("Quick Open did not appear.") }
        try await captureWindow("window-quick-open", sheet: quick)
        app.quick.dismiss()
        try await Task.sleep(for: .milliseconds(400))

        guard let search = app.findInFolder(), let sheet = search.window else {
            throw AppError("Folder search did not appear.")
        }
        search.options.mode = .regex
        search.find.stringValue = #"\b(light)\b"#
        search.replacement.stringValue = "white $1"
        search.include.stringValue = "**/*.md"
        search.preview.performClick(nil)
        try await captureWindow("window-folder", sheet: sheet)
        check(!search.files.isEmpty && search.detail.match != nil, "Show a folder search preview")
        search.close.performClick(nil)
        try await Task.sleep(for: .milliseconds(400))

        let source = """
            sequenceDiagram
                participant S as Source
                participant P as Prism
                participant D as Detector
                S->>P: White light
                P->>D: Red (650 nm)
                P->>D: Green (530 nm)
                P->>D: Blue (470 nm)
            """
        guard let diagram = DiagramEditor.show(in: app.window, source: source, commit: { _ in false }),
            let panel = diagram.window
        else { throw AppError("The diagram editor did not appear.") }
        try await captureWindow("window-diagram", sheet: panel)
        check(diagram.preview.rendered, "Show the rendered diagram in its sheet")
        diagram.cancel.performClick(nil)
    }

    @MainActor private func captureWindow(_ name: String, sheet: NSWindow? = nil) async throws {
        guard app.testing, sheet == nil || sheet === app.window.attachedSheet else {
            throw AppError("Window captures require an isolated test window or its own sheet.")
        }
        let window = sheet ?? app.window
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(700))
        if sheet == nil {
            let header = app.view.header
            let controls = [
                header.back, header.forward, header.formatting, header.modeItem, header.star, header.actions,
            ]
            check(controls.allSatisfy { $0.isVisible }, "Keep all toolbar actions visible in \(name)")
        }
        let content = try await SCShareableContent.currentProcess
        let id = CGWindowID(window.windowNumber)
        guard
            let own = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == getpid() })
        else { throw AppError("The test window is unavailable.") }
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let config = SCScreenshotConfiguration()
        config.ignoreShadows = true
        config.showsCursor = false
        config.includeChildWindows = false
        config.width = Int(window.frame.width.rounded())
        config.height = Int(window.frame.height.rounded())
        let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
        guard let image = output.sdrImage,
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw AppError("WindowServer returned no image.") }
        try png.write(to: directory.appendingPathComponent(name + ".png"))
        check(
            image.width == config.width && image.height == config.height && png.count > 12000,
            "Capture \(name) with WindowServer")
    }
}
