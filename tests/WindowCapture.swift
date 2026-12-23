import AppKit
import ScreenCaptureKit

// Only built into the debug test runner. Capture just our own synthetic window,
// so WindowServer draws the backdrop, glass, title bar and controls together.
extension Verification {
    func captureWindows() {
        Task { @MainActor in
            do {
                try await captureWindow("window-light")
                app.window.appearance = NSAppearance(named: .darkAqua)
                try await captureWindow("window-dark")
                app.window.appearance = NSAppearance(named: .aqua)
                try await Task.sleep(for: .milliseconds(750))
                app.window.setContentSize(NSSize(width: 780, height: 600))
                try await captureWindow("window-compact")
                app.window.setContentSize(NSSize(width: 1300, height: 760))
                let scroll = app.editor.scroll
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 210))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await captureWindow("window-scroll")
                app.view.openFind(replace: true)
                try await captureWindow("window-find")
            } catch {
                check(false, "Capture the test window — \(error.localizedDescription)")
            }
            finish()
        }
    }

    @MainActor private func captureWindow(_ name: String) async throws {
        guard app.testing else { throw AppError("Window captures require an isolated test folder.") }
        let window = app.window
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(700))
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
