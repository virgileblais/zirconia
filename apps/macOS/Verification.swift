import AVKit
import AppKit
import MetalKit
import PDFKit
import QuickLookUI
import WebKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

/// Integration checks run in a fresh temporary workspace. Only snapshots and
/// the check log are written to the caller's output directory.
final class Verification {
    let app: Workspace
    let directory: URL
    private var failures = [String]()
    private var checks = 0
    private var log = ""
    private var editor: SourceEditor { app.editor }
    private let fm = FileManager.default

    init(_ app: Workspace, directory: URL) {
        self.app = app
        self.directory = directory
    }
    private func trace(_ text: String) {
        print(text)
        fflush(stdout)
        log += text + "\n"
    }
    func check(_ value: @autoclosure () -> Bool, _ name: String) {
        checks += 1
        if value() {
            trace("PASS  " + name)
        } else {
            trace("FAIL  " + name)
            failures.append(name)
        }
    }
    func after(_ seconds: Double, _ callback: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: callback)
    }
    func performCommand(_ menu: String, _ title: String, in workspace: Workspace? = nil) -> Bool {
        guard let submenu = NSApp.mainMenu?.item(withTitle: menu)?.submenu,
            let item = submenu.item(withTitle: title), let action = item.action, item.target == nil
        else {
            check(false, "Find an untargeted command for \(title)")
            return false
        }
        // Accessory tests have no NSApp.keyWindow. Start at the tested window’s
        // real first responder without taking focus from the foreground app.
        let window = (workspace ?? app).window
        let responder = window.firstResponder ?? window
        return window.validateMenuItem(item) && responder.tryToPerform(action, with: item)
    }
    func run() {
        do { try fm.createDirectory(at: directory, withIntermediateDirectories: true) } catch {
            trace(error.localizedDescription)
            exit(1)
        }
        app.window.appearance = NSAppearance(named: .aqua)
        app.window.setFrameOrigin(NSPoint(x: -6000, y: 50))
        app.window.orderFront(nil)
        after(180) {
            self.check(false, "Integration timeout")
            self.finish()
        }
        trace("Starting native checks…")
        check(
            NSImage.zirconiaLogo?.isValid == true && NSApp.applicationIconImage.isValid,
            "Load the current bundled logo for the Dock and workspace")
        testSourceSelection()
        app.didLoad = { [weak self] in
            guard let self else { return }
            self.app.didLoad = nil
            self.after(0.9) {
                // The palette needs a formatting strip attached to a document window.
                self.testToolbarCustomization(self.app.view.toolbar)
                #if WINDOW_CAPTURES
                    if CommandLine.arguments.contains("--glass") {
                        self.captureWindows()
                        return
                    }
                #endif
                if CommandLine.arguments.contains("--tree") {
                    self.testTreeEdits { self.finish() }
                } else if CommandLine.arguments.contains("--model") {
                    self.testModel(only: true)
                } else if CommandLine.arguments.contains("--batch") {
                    self.testFolderReplacement { self.finish() }
                } else if CommandLine.arguments.contains("--find") {
                    self.testReplacement { self.finish() }
                } else if CommandLine.arguments.contains("--diagrams") {
                    self.testDiagrams { self.finish() }
                } else {
                    self.initial()
                }
            }
        }
        app.start()
        check(
            NSApp.mainMenu?.item(withTitle: "Links") == nil
                && NSApp.mainMenu?.item(withTitle: "Format")?.submenu?.item(withTitle: "Add Property…") == nil,
            "Expose link commands without a separate Links or properties menu")
        check(
            app.vault == nil && app.view.welcome != nil && !app.view.sidebarVisible && !app.view.header.bar.isVisible
                && !fm.fileExists(atPath: app.fixture.path),
            "First launch offers Open Folder without creating sample notes")
        snapshot("welcome")
        do {
            try fm.createDirectory(at: app.fixture.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: directory.appendingPathComponent("Notebook"), to: app.fixture)
            guard app.use(app.fixture, path: NotebookFixture.home) else { throw AppError("Open the test folder") }
            app.nav.favorites = NotebookFixture.pinned
            app.nav.icons = NotebookFixture.icons
            app.nav.expandFolders(NotebookFixture.expanded)
        } catch {
            check(false, error.localizedDescription)
            finish()
        }
    }
    func snapshot(_ name: String, of component: Panel? = nil) {
        let root = component ?? app.view
        app.window.contentView?.layoutSubtreeIfNeeded()
        app.window.displayIfNeeded()
        let area = root.bounds
        guard let rep = root.bitmapImageRepForCachingDisplay(in: area) else {
            check(false, "Create " + name)
            return
        }
        // Component snapshots check content and layout. The debug window
        // captures exercise actual glass compositing through WindowServer.
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.page.setFill()
            area.fill()
            for view in root.subviews where !view.isHidden && !view.bounds.isEmpty {
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                var target = view.frame
                target.origin.y = area.height - target.maxY
                if let image = bitmap.cgImage {
                    context.cgContext.draw(image, in: target)
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        do {
            guard let data = rep.representation(using: .png, properties: [:]) else { throw AppError("Capture failed") }
            try data.write(to: directory.appendingPathComponent(name + ".png"))
            trace("Rendered \(name) at \(rep.pixelsWide) × \(rep.pixelsHigh)")
        } catch { check(false, error.localizedDescription) }
    }

    private func initial() {
        trace("Loaded \(app.current), viewport \(editor.bounds), text \(editor.text.frame)")
        check(app.current == NotebookFixture.home && app.loaded, "Open test note")
        check(app.nav.displayedFileCount >= 9, "Load nested files on demand")
        check(editor.text.textStorage != nil && editor.text.string.contains("The color of light"), "Populate TextKit")
        check(!editor.text.string.contains("![[") && editor.text.string.contains("\u{fffc}"), "Replace block markup")
        check(editor.model.fields.count == 3, "Read front matter")
        let blocks = editor.model.blocks
        for b in blocks where b.kind != "meta" {
            trace(
                "Block \(b.kind) \(b.start)–\(b.end): \(editor.blockView(at:b.start)?.frame.debugDescription ?? "nil")")
            check(editor.blockView(at: b.start)?.frame.width ?? 0 > 300, "Layout " + b.kind)
        }
        if let start = blocks.first(where: { $0.kind == "embed" })?.start,
            let embed = editor.blockView(at: start) as? EmbedWidget
        {
            check(embed.preview?.content is ImageViewport, "Render SVG in the note")
            embed.hovered = true
            embed.layoutSubtreeIfNeeded()
            let surface = embed.subviews.compactMap { $0 as? Glass }.first
            check(
                surface?.content.subviews.compactMap { $0 as? NSButton }.count == 3 && surface?.tintColor == nil
                    && surface?.content.stroke == nil && surface?.content.fill == nil,
                "Present attachment actions on a single untinted glass surface")
            embed.hovered = false
            check(surface?.superview == nil, "Remove attachment controls when the pointer leaves")
        } else {
            check(false, "Image widget")
        }
        snapshot("live")
        checkHeader(in: app)
        let scroll = editor.scroll
        check(
            scroll.contentInsets.top == 0 && abs(scroll.contentView.bounds.minY) < 1
                && scroll.convert(scroll.bounds, to: nil).maxY <= app.window.contentLayoutRect.maxY + 1,
            "Open the first line below the native toolbar")
        let clip = scroll.contentView
        let top = clip.bounds.origin
        let bottom = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: editor.text.frame.height)).origin
        clip.scroll(to: bottom)
        if let block = editor.model.blocks.first(where: { $0.kind == "embed" }) {
            editor.blockView(at: block.start)?.onHeightChange?()
        }
        check(
            bottom.y > top.y && abs(clip.bounds.minY - bottom.y) < 1
                && app.view.split?.document.bottomAlignedAccessoryViewControllers.isEmpty == true,
            "Keep the last line in view without a document footer when an embed redraws")
        clip.scroll(to: top)
        scroll.reflectScrolledClipView(clip)
        let header = app.view.header
        check(
            header.breadcrumbs.pathItems.map(\.title) == app.current.parentPath.split(separator: "/").map(String.init)
                && header.breadcrumbs.pathItems.allSatisfy { $0.image == nil },
            "Breadcrumbs contain only parent folders")
        header.showParents(of: "Top/Child/Note.md")
        check(header.breadcrumbs.pathItems.map(\.title) == ["Top", "Child"], "Preserve all parent folders")
        header.showParents(of: "Root.md")
        check(header.location.isHidden && header.breadcrumbs.pathItems.isEmpty, "Leave the root title area clear")
        header.showParents(of: app.current)
        let actions = app.fileMenu([Entry(path: app.current)])
        let settings = app.manager.settings
        check(
            (NSApp as? ZirconiaApplication)?.preferences === app.prefs && settings.alertSounds.state == .on
                && app.prefs.playAlertSounds, "Start with invalid-action sounds enabled")
        settings.alertSounds.performClick(nil)
        check(!app.editor.text.playAlertSounds && !app.prefs.playAlertSounds, "Mute invalid actions in the editor")
        settings.alertSounds.performClick(nil)
        check(
            NSApp.mainMenu?.items.first?.submenu?.item(withTitle: "Settings…")?.keyEquivalent == ","
                && settings.confirmTrash.state == .off && !app.prefs.confirmTrash,
            "Offer Settings with deletion confirmation off by default")
        settings.confirmTrash.performClick(nil)
        let confirmation = Workspace.trashConfirmation(for: [Entry(path: app.current)])
        check(
            app.prefs.confirmTrash && actions.item(withTitle: "Move to Trash") != nil && confirmation.buttons.count == 2
                && confirmation.buttons[0].hasDestructiveAction && confirmation.buttons[0].keyEquivalent.isEmpty
                && confirmation.buttons[1].title == "Cancel"
                && confirmation.window.defaultButtonCell === confirmation.buttons[1].cell,
            "Default to Cancel when deletion confirmation is enabled")
        settings.confirmTrash.performClick(nil)
        check(!app.prefs.confirmTrash, "Turn off deletion confirmation again")
        check(
            app.window.titleVisibility == .hidden && app.window.representedURL == nil
                && actions.item(withTitle: "Rename") != nil
                && actions.item(withTitle: "Copy File Link") != nil,
            "Keep document commands in the file tree and the filename out of the title bar")
        check(
            performCommand("View", "Toggle Formatting Bar") && header.formatting.isHidden
                && !header.modeItem.isHidden && performCommand("View", "Toggle Formatting Bar")
                && !header.formatting.isHidden,
            "Toggle the formatting strip independently of Live and Raw")
        let inset = editor.text.textContainerInset.width
        let overflow = app.view.toolbar.moreMenu()
        overflow.performActionForItem(at: overflow.indexOfItem(withTitle: "Use full page width"))
        app.view.layoutSubtreeIfNeeded()
        check(
            editor.fullWidth && editor.text.textContainerInset.width < inset
                && app.view.toolbar.widthButton.image != nil, "Expand to full page width from the toolbar")
        check(
            performCommand("View", "Toggle Full Page Width") && !editor.fullWidth, "Restore reading width through View")
        app.view.layoutSubtreeIfNeeded()
        app.window.appearance = NSAppearance(named: .darkAqua)
        after(0.45) {
            self.snapshot("dark")
            self.app.window.appearance = NSAppearance(named: .aqua)
            self.app.window.setContentSize(NSSize(width: 780, height: 600))
            self.after(0.25) {
                self.snapshot("compact")
                self.checkHeader(in: self.app)
                self.check(
                    !self.app.view.toolbar.highlight.isHidden
                        && self.app.view.toolbar.moreMenu().indexOfItem(withTitle: "Use full page width") >= 0,
                    "Keep highlighting visible and width accessible on compact screens")
                self.check(self.editor.bounds.width > 440, "A compact window keeps a wide editor")
                self.app.window.setContentSize(NSSize(width: 1300, height: 848))
                self.after(0.25) { self.editing() }
            }
        }
    }

    private func editing() {
        let initial = editor.source
        check(performCommand("View", "Toggle Live/Raw"), "Route a menu command through the window responder chain")
        check(!editor.live && editor.text.string == initial, "Raw Markdown round trip")
        snapshot("raw")
        app.view.mode.selectedSegment = 0
        check(app.view.mode.sendAction(app.view.mode.action, to: app.view.mode.target), "Send the native mode action")
        check(editor.live && app.view.mode.selectedSegment == 0, "Switch back to Live with the segmented control")
        let start = initial.ns.range(of: "A glass prism").location
        guard start != NSNotFound else {
            check(false, "Missing paragraph")
            finish()
            return
        }
        editor.focus(NSRange(location: start, length: 0))
        check(editor.text.string.contains("[[Visible spectrum|visible spectrum]]"), "Expose Markdown on active line")
        app.window.makeFirstResponder(editor.text)
        editor.text.insertText("🔹 ", replacementRange: editor.text.selectedRange())
        check(
            editor.source == initial.replacing(NSRange(location: start, length: 0), with: "🔹 "),
            "Type at a projected offset")
        clickMouseButton(3)
        check(
            app.edited && app.current == NotebookFixture.home, "Back at the start of history leaves pending edits alone"
        )
        after(0.2) {
            self.check(self.performCommand("Edit", "Undo"), "Route Undo through the Edit menu")
            self.check(self.editor.source == initial, "Undo by source range")
            self.editor.foldAll(true)
            self.check(
                self.editor.text.string.contains("Show section") && !self.editor.text.string.contains("A glass prism"),
                "Fold headings")
            self.editor.foldAll(false)
            self.check(self.editor.text.string.contains("A glass prism"), "Unfold headings")
            if let block = self.editor.model.blocks.first(where: { $0.kind == "table" }),
                let unselected = self.editor.blockView(at: block.start) as? TableWidget
            {
                self.check(!unselected.isActive, "Start tables without a selected cell")
            }
            self.editor.jump("table=1&cell=C2")
            guard let start = self.editor.model.blocks.first(where: { $0.kind == "table" })?.start,
                let table = self.editor.blockView(at: start) as? TableWidget
            else {
                self.check(false, "Native table unavailable")
                self.finish()
                return
            }
            self.check(table.isActive && table.row == 1 && table.col == 2, "Follow a table cell link")
            self.editor.jump("table=1")
            self.check(
                !table.isActive && self.app.window.firstResponder === self.editor.text,
                "A link to the whole table leaves every cell inactive")
            self.editor.jump("table=1&cell=C2")
            self.check(
                table.menuForSelection().item(withTitle: "Copy Cell Link") != nil
                    && table.menuForSelection().item(withTitle: "Copy Row Link") == nil,
                "Offer only the relevant link for a selected cell")
            self.snapshot("table")
            self.check(
                table.handleKey(36) && table.row == 2 && table.col == 2 && table.sheet.rows.count == 4,
                "Return inserts a row beneath the selected cell")
            self.check(
                table.handleKey(48) && table.row == 2 && table.col == 3 && table.handleKey(48, shift: true)
                    && table.row == 2 && table.col == 2, "Tab appends a column and Shift-Tab returns")
            table.apply("deleteColumn", atColumn: 3)
            table.select(2, 2)
            table.apply("deleteRow")
            let beforeMove = table.sheet.source
            table.select(2, -1)
            self.check(
                table.apply("moveRow", atRow: 2, target: 0) && table.row == 0
                    && table.sheet.rows[0][0] == "Violet", "Move a row using the grid's source edit")
            table.apply("moveRow", atRow: 0, target: 2)
            table.select(-1, 0)
            self.check(
                table.apply("moveColumn", atColumn: 0, target: 2) && table.col == 2
                    && table.sheet.rows[0][2] == "Red", "Move a data column independently of the row numbers")
            table.apply("moveColumn", atColumn: 2, target: 0)
            self.check(table.sheet.source == beforeMove, "Round-trip row and column drags preserve the Markdown")
            table.select(0, 1, edit: true)
            if let field = self.app.window.firstResponder as? NSTextView, field.isFieldEditor {
                field.insertText("600", replacementRange: NSRange(location: 0, length: field.string.units))
                self.app.window.makeFirstResponder(self.editor.text)
                self.check(
                    !table.isActive && table.selectedValues.isEmpty, "Leaving the inline field clears the selection")
            } else {
                self.check(false, "Focus the editor inside the cell")
                table.apply("set", value: "600")
            }
            self.check(self.editor.source.contains("| Red | 600 | =ROUND("), "Write one cell, retain formulas")
            self.check(
                self.editor.blockView(at: start) === table && table.sheet.values.first?.last == "499.7",
                "Recalculate without replacing the native grid")
            self.editor.jump("col=C")
            self.check(
                table.selectedValues == table.sheet.headers[2] + "\n499.7\n565.6\n731.2", "Link to a calculated column")
            self.editor.jump("row=3")
            self.check(table.selectedValues == "\tViolet\t410\t731.2", "Link to a table row")
            table.apply("column")
            table.select(0, 3)
            table.apply("paste", value: "10\t20\r\n15\t35\r\n")
            self.check(
                table.sheet.headers.count == 5 && table.sheet.values[1].last == "35",
                "Paste a rectangle into the live grid")
            table.select(1, 3)
            table.apply("fill")
            self.check(table.sheet.source.contains("B3,1) | 20 |"), "Extend a sequence with Fill Down")
            table.select(0, 1)
            table.apply("insertColumn")
            self.check(
                table.sheet.source.contains("/C1,1)") && table.sheet.source.contains("format D > 700"),
                "Move formulas and formatting with a column")
            table.apply("deleteColumn")
            self.check(
                table.sheet.source.contains("/B1,1)") && table.sheet.source.contains("format C > 700"),
                "Restore references after column deletion")
            table.select(0, 3)
            table.apply("sort", value: "desc")
            self.check(
                table.sheet.rows.first?.first == "Violet"
                    && table.sheet.source.contains("410 | =ROUND(299792.458/B1,1)"),
                "Sort and adjust relative references")
            let sorted = self.editor.source
            self.editor.undo.undo()
            self.check(
                self.editor.source != sorted && self.editor.blockView(at: start) is TableWidget,
                "Undo a table change without exposing its Markdown")
            self.editor.undo.redo()
            self.check(
                self.editor.source == sorted && self.editor.blockView(at: start) is TableWidget,
                "Redo a table change with the grid still visible")
            self.check(self.app.flush(), "Save edited note")
            let disk = try? String(
                contentsOf: self.app.fixture.appendingPathComponent(NotebookFixture.home), encoding: .utf8)
            self.check(disk == self.editor.source && disk?.contains("\u{fffc}") == false, "Disk contains only source")
            self.testModel()
        }
    }
    // AppKit view caching omits CAMetalLayer. Copy the resolved frame before
    // presenting so this check examines genuine GPU output even off screen.
    private func captureModel(_ canvas: ModelCanvas, name: String) -> Double {
        var pixels: MTLBuffer?
        var submitted: MTLCommandBuffer?
        var width = 0
        var height = 0
        var stride = 0
        canvas.inspectFrame = { command, texture in
            width = texture.width
            height = texture.height
            stride = ((width * 4 + 255) / 256) * 256
            guard let copy = texture.device.makeBuffer(length: stride * height, options: .storageModeShared),
                let blit = command.makeBlitCommandEncoder()
            else { return }
            blit.copy(
                from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: width, height: height, depth: 1), to: copy, destinationOffset: 0,
                destinationBytesPerRow: stride, destinationBytesPerImage: stride * height)
            blit.endEncoding()
            submitted = command
            pixels = copy
        }
        canvas.draw()
        canvas.inspectFrame = nil
        submitted?.waitUntilCompleted()
        guard submitted?.status == .completed, let pixels, width > 0, height > 0 else {
            trace(submitted?.error?.localizedDescription ?? "No Metal readback")
            return 0
        }
        let bytes = pixels.contents().assumingMemoryBound(to: UInt8.self)
        let bg = Int(bytes[2])
        var changed = 0
        for y in 0..<height {
            for x in 0..<width {
                if abs(Int(bytes[y * stride + 4 * x + 2]) - bg) > 16 { changed += 1 }
            }
        }
        let data = Data(bytes: bytes, count: stride * height)
        if let provider = CGDataProvider(data: data as CFData),
            let cg = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
            let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        {
            try? png.write(to: directory.appendingPathComponent(name + ".png"))
        }
        trace("Metal \(name): \(changed) of \(width*height) pixels differ from the background")
        return Double(changed) / Double(width * height)
    }
    private func testModel(only: Bool = false) {
        app.open("Attachments/Prism.obj")
        after(1.0) {
            if let canvas = (self.app.preview?.content as? ModelView)?.canvas {
                let coverage = self.captureModel(canvas, name: "prism")
                self.check(canvas.frames > 0, "Submit Metal model frame")
                self.check(coverage > 0.02 && coverage < 0.9, "Read shaded OBJ geometry from the Metal drawable")
                let buttons = canvas.superview?.subviews.compactMap { $0 as? NSButton } ?? []
                self.check(
                    buttons.count == 2 && buttons.allSatisfy { $0.isBordered && $0.bezelStyle == .glass },
                    "Use native glass controls for Home and Fit")
                self.snapshot("orientation")
                let start = canvas.camera
                let anchor = NSPoint(x: canvas.bounds.midX + 52, y: canvas.bounds.midY)
                func middle(_ type: CGEventType, x: CGFloat = 0, clicks: Int64 = 1, shift: Bool = false) {
                    guard
                        let mouse = CGEvent(
                            mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: 100),
                            mouseButton: .center)
                    else { return }
                    mouse.setIntegerValueField(.mouseEventClickState, value: clicks)
                    mouse.flags = shift ? .maskShift : []
                    guard let event = NSEvent(cgEvent: mouse) else { return }
                    switch type {
                    case .otherMouseDown: canvas.otherMouseDown(with: event)
                    case .otherMouseDragged: canvas.otherMouseDragged(with: event)
                    default: canvas.otherMouseUp(with: event)
                    }
                }
                middle(.otherMouseDown)
                middle(.otherMouseDragged, x: 28)
                middle(.otherMouseUp, x: 28)
                self.check(
                    canvas.camera.pan.x > 0 && start.rotation == canvas.camera.rotation,
                    "Middle drag pans without rotating the model")
                middle(.otherMouseDown, shift: true)
                middle(.otherMouseDragged, x: 65, shift: true)
                middle(.otherMouseUp, x: 65, shift: true)
                let orbit = canvas.camera.rotation
                self.check(orbit != start.rotation, "Shift-middle drag orbits around the Z axis")
                middle(.otherMouseDown, clicks: 2)
                middle(.otherMouseUp, clicks: 2)
                self.check(
                    canvas.camera.rotation == orbit && canvas.camera.pan == .zero,
                    "Fit preserves the current orientation")
                canvas.home()
                canvas.zoom(by: 1.28, at: anchor)
                let zoomed = self.captureModel(canvas, name: "zoom")
                self.check(
                    zoomed > coverage * 1.4 && canvas.camera.pan.x < 0,
                    "Cursor-centered zoom changes the shaded Metal frame")
                for face in ModelCamera.Face.allCases {
                    canvas.align(face)
                    self.check(
                        canvas.camera.rotation.act(face.normal).z > 0.999,
                        "Orient the model to the \(face.rawValue) face")
                }
                canvas.home()
                self.check(
                    self.app.view.mode.label(forSegment: 0) == "Live"
                        && self.app.view.mode.label(forSegment: 1) == "Raw"
                        && self.app.view.header.modeItem.isVisible, "Use Live and Raw in the model viewer")
            } else {
                self.check(false, "Load Metal model")
            }
            if only {
                self.finish()
                return
            }
            self.testNavigation()
            self.app.didLoad = {
                self.app.didLoad = nil
                self.after(0.12) {
                    self.check(
                        self.app.current == NotebookFixture.home && self.editor.source.contains("| Red | 600 |"),
                        "Return to saved note")
                    self.app.follow("Refraction#^normal")
                    self.after(0.35) {
                        self.check(self.app.current == "Research/Refraction.md", "Resolve note name")
                        self.check(!self.app.view.forward.isEnabled, "Following a new link clears forward history")
                        self.check(
                            self.editor.source.slice(self.editor.sourceSelection).contains("perpendicular"),
                            "Select linked block")
                        self.testSearch()
                    }
                }
            }
            self.clickMouseButton(3)
        }
    }
    func clickMouseButton(_ number: Int64, in workspace: Workspace? = nil) {
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            let mouse = CGEvent(
                mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .center)
            mouse?.setIntegerValueField(.mouseEventButtonNumber, value: number)
            guard let mouse, let event = NSEvent(cgEvent: mouse) else {
                check(false, "Create mouse event for button \(number)")
                return
            }
            (workspace ?? app).window.sendEvent(event)
        }
    }
    private func testNavigation() {
        let model = app.current
        let image = "Attachments/Dispersion.svg"
        app.open(image)
        check(!performCommand("Format", "Bold"), "Disable formatting commands in a preview")
        clickMouseButton(2)
        clickMouseButton(5)
        check(app.current == image, "Middle and unrelated mouse buttons leave history alone")
        clickMouseButton(3)
        check(app.current == model && app.view.forward.isEnabled, "A thumb button press and release go back once")
        clickMouseButton(4)
        check(app.current == image && !app.view.forward.isEnabled, "Forward returns to the image preview")

        // AppKit has no public factory for a discrete swipe event.
        final class Swipe: NSEvent {
            var horizontal: CGFloat = 1
            override var type: NSEvent.EventType { .swipe }
            override var deltaX: CGFloat { horizontal }
            override var deltaY: CGFloat { 0 }
        }
        let swipe = Swipe()
        app.window.sendEvent(swipe)
        check(app.current == model, "A left swipe goes back")
        swipe.horizontal = -1
        app.window.sendEvent(swipe)
        check(app.current == image, "A right swipe goes forward")
        app.updateHistoryPaths { $0 == image ? nil : $0 }
        check(app.current.isEmpty && app.view.back.isEnabled, "Retain Back after removing the active document")
        clickMouseButton(3)
        check(app.current == model && !app.view.forward.isEnabled, "Mouse Back skips a removed preview")
        app.open(image)
        app.updateHistoryPaths { $0 == image ? nil : $0 }
        app.view.back.run?()
        check(app.current == model && !app.view.forward.isEnabled, "Toolbar Back skips a removed preview")
    }
    private func testSearch() {
        app.view.openFind()
        app.view.find.field.stringValue = "focal"
        app.view.find.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        app.view.find.field.stringValue = "light"
        app.view.find.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        trace("Find selection \(editor.sourceSelection) = \(editor.source.slice(editor.sourceSelection))")
        check(editor.source.slice(editor.sourceSelection).lowercased() == "light", "Select an in-file match")
        app.view.closeFind()
        app.quickOpen()
        after(0.5) {
            self.clickMouseButton(3)
            self.check(self.app.current == "Research/Refraction.md", "Ignore navigation behind Quick Open")
            self.check(!self.performCommand("View", "Toggle Sidebar"), "Disable workspace commands behind a sheet")
            self.check(self.app.quick.hasKeyboardFocus, "Quick Open receives keyboard focus")
            self.check(self.app.quick.resultCount >= 9, "Quick Open lists indexed files")
            if let field = self.app.window.attachedSheet?.firstResponder as? NSTextView {
                field.insertText("Prism study", replacementRange: NSRange(location: 0, length: field.string.units))
                field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
            self.after(0.55) {
                self.check(
                    self.app.current == "Projects/Prism study.md", "Fast Return uses the newest Quick Open query")
                if self.app.window.attachedSheet != nil { self.app.quick.dismiss() }
                self.testMetadataSearch()
            }
        }
    }

    private func testMetadataSearch() {
        app.searchVault("#optics")
        after(0.45) {
            self.check(self.app.nav.resultCount == 3, "Filter the sidebar by a front matter tag")
            self.snapshot("tag-search", of: self.app.nav)
            guard let input = self.app.nav.search.currentEditor() as? NSTextView else {
                self.check(false, "Keep focus in Search after the first query")
                self.testSearchOperators()
                return
            }
            input.insertText("missing-query", replacementRange: NSRange(location: 0, length: input.string.units))
            self.check(self.app.nav.resultCount == 0, "Clear old matches as the next search starts")
            input.insertText("", replacementRange: NSRange(location: 0, length: input.string.units))
            input.insertText("property:status=In progress", replacementRange: .init(location: 0, length: 0))
            self.after(0.45) {
                self.check(
                    self.app.nav.resultCount == 1 && self.app.nav.searchTerm == "In progress",
                    "Filter the sidebar by an exact property value")
                self.testSearchOperators()
            }
        }
    }

    private func testSearchOperators() {
        app.searchVault("\"light changes direction\" AND #optics NOT aurora after:01-01-2000")
        after(0.45) {
            self.check(self.app.nav.resultCount == 1, "Combine phrases, tags, exclusion and dates in the sidebar")
            if let input = self.app.window.firstResponder as? NSTextView {
                input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
            self.after(0.45) {
                self.check(
                    self.app.current == "Research/Refraction.md"
                        && self.editor.source.slice(self.editor.sourceSelection).lowercased()
                            == "light changes direction",
                    "Jump to the matching phrase when opening a Boolean result")
                self.app.nav.endSearch(restoreFocus: true)
                self.testWatching()
            }
        }
    }
    private func testWatching() {
        let file = app.fixture.appendingPathComponent("External.md")
        do {
            try "# Synced note\n\nAlphaquartz\n".write(to: file, atomically: true, encoding: .utf8)
        } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        after(1.7) {
            let result = try? self.app.vault?.search("alphaquartz")
            self.check(result?.first?.path == "External.md", "File events index a new note")
            self.app.didLoad = {
                self.app.didLoad = nil
                self.after(0.25) {
                    try? "# Synced note\n\nBetaquartz\n".write(to: file, atomically: true, encoding: .utf8)
                    self.after(1.6) {
                        self.check(self.editor.source.contains("Betaquartz"), "Externally updated content reloads")
                        guard self.editor.source.contains("Betaquartz") else {
                            self.testPlainText()
                            return
                        }
                        self.editor.focus(NSRange(location: self.editor.source.units, length: 0))
                        self.editor.text.insertText(
                            "Additional text.", replacementRange: self.editor.text.selectedRange())
                        self.after(0.45) {
                            let disk = try? String(contentsOf: file, encoding: .utf8)
                            self.check(
                                disk == self.editor.source && disk?.hasSuffix("Additional text.") == true
                                    && !self.app.edited, "Autosave writes the edited source")
                            self.testPlainText()
                        }
                    }
                }
            }
            let priorSelection = self.editor.sourceSelection
            let priorText = self.editor.text.string
            self.app.open("External.md")
            self.check(
                !self.editor.isHidden && !self.editor.text.isEditable && self.editor.text.string == priorText
                    && self.editor.sourceSelection == priorSelection,
                "Keep the old editor and selection visible until the new note is ready")
        }
    }

    private func testPlainText() {
        let file = app.fixture.appendingPathComponent("Example.py")
        let source = "def welcome(name):\n    return 'Hello ' + name\n"
        do { try source.write(to: file, atomically: true, encoding: .utf8) } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.check(
                !self.editor.markdown && !self.editor.live && self.editor.source == source,
                "Open Python as editable source")
            let color =
                self.editor.text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            self.check(color != nil && color != .ink, "Apply syntax colors")
            self.editor.replace(NSRange(location: source.units, length: 0), with: "\nprint(welcome('Zirconia'))\n")
            self.check(self.app.flush(), "Save Python source")
            self.testMedia()
        }
        app.open("Example.py")
    }

    private func testMedia() {
        let assets = directory.appendingPathComponent("fixtures", isDirectory: true)
        let folder = app.fixture.appendingPathComponent("Fixtures")
        do {
            if fm.fileExists(atPath: assets.path) {
                try fm.copyItem(at: assets, to: folder)
            } else {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let pdf = PDFDocument()
            if let page = PDFPage(image: NSApp.applicationIconImage) {
                pdf.insert(page, at: 0)
                _ = pdf.write(to: folder.appendingPathComponent("example.pdf"))
            }
        } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        let files = ["example.pdf", "document.docx", "image.webp", "clip.mp3", "clip.m4a", "film.mov", "film.mp4"]
        testPreview(files, folder: folder)
    }

    private func testPreview(_ files: [String], folder: URL) {
        guard let name = files.first else {
            testLiveChanges()
            return
        }
        let remaining = Array(files.dropFirst())
        if !fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
            trace("No optional fixture for \(name)")
            testPreview(remaining, folder: folder)
            return
        }
        let kind = FileKind(name)
        let anchor = kind == .audio ? "t=31,47" : kind == .video ? "t=1,3" : ""
        app.open("Fixtures/" + name, fragment: anchor)
        after(0.65) {
            let preview = self.app.preview?.content
            switch kind {
            case .image: self.check((preview as? NSScrollView)?.documentView is NSImageView, "Decode \(name)")
            case .pdf: self.check((preview as? PDFView)?.document?.pageCount == 1, "Read PDF page")
            case .document: self.check((preview as? QLPreviewView)?.previewItem != nil, "Pass DOCX to Quick Look")
            case .audio, .video:
                let player = preview as? PlaybackView
                let item = player?.player.currentItem
                self.check(item?.status == .readyToPlay, "AVFoundation ready for \(name)")
                let second: Double = kind == .audio ? 31 : 1
                let end: Double = kind == .audio ? 47 : 3
                let actual = player?.player.currentTime().seconds ?? -1
                self.check(
                    abs(actual - second) < 0.05 && item?.forwardPlaybackEndTime.seconds == end,
                    "Seek and trim \(name)")
                if kind == .audio {
                    self.check(
                        player?.subviews.compactMap { $0 as? Glass }.count == 1,
                        "Group playback controls on a single glass surface")
                } else {
                    self.check(
                        player?.subviews.contains { ($0 as? NSButton)?.bezelStyle == .glass } == true,
                        "Use a glass button for the video timestamp link")
                }
                if name == "clip.m4a" { self.snapshot("audio") }
            default: break
            }
            self.testPreview(remaining, folder: folder)
        }
    }

    private func testLiveChanges() {
        let file = "50% #2 [diamond].mdx"
        let rich = "---\nstatus: Draft\n---\n# Test 💎\n\nOne **bold** word\n\n==blue:Color== H~2~O and x^2^\n\n**End**"
        do { try rich.write(to: app.fixture.appendingPathComponent(file), atomically: true, encoding: .utf8) } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.check(
                self.app.current == file && self.editor.markdown && self.editor.live,
                "Follow escaped path to editable MDX")
            let text = self.editor.text
            self.check(
                text.string.hasPrefix("Test 💎") && text.string.hasSuffix("End"), "Hide metadata and closing emphasis")
            let pos = text.string.ns.range(of: "Color")
            self.check(
                pos.location != NSNotFound
                    && text.textStorage?.attribute(.backgroundColor, at: pos.location, effectiveRange: nil) != nil,
                "Custom highlight in Live mode")
            self.check(
                text.string.contains("H2O and x2") && self.editor.model.spans.contains(where: { $0.kind == "sup" }),
                "Superscript and subscript markup")
            let bold = rich.ns.range(of: "bold")
            self.editor.focus(NSRange(location: bold.end, length: 0))
            self.check(
                text.string.contains("**bold**") && !text.string.contains("==blue:"), "Expose only the active paragraph"
            )
            text.insertText(" 💎", replacementRange: text.selectedRange())
            self.after(0.25) {
                let modified = rich.replacing(NSRange(location: bold.end, length: 0), with: " 💎")
                self.check(
                    self.editor.source == modified && text.string.contains("**bold 💎**"),
                    "Live line repaint after typing")
                self.editor.focus(NSRange(location: modified.ns.range(of: "Color").location, length: 0))
                self.check(
                    text.string.contains("One bold 💎 word") && text.string.contains("==blue:Color=="),
                    "Restore previous paragraph formatting")
                self.editor.focus(NSRange(location: modified.units, length: 0), edit: false)
                text.selectAll(nil)
                self.check(self.editor.copySource() == modified, "Select All includes hidden Markdown")
                text.insertText("# New\n\nBody", replacementRange: text.selectedRange())
                self.check(self.editor.source == "# New\n\nBody", "Replace All removes hidden Markdown")
                self.after(0.22) {
                    self.editor.undo.undo()
                    if self.editor.source != modified {
                        self.trace("Restored MDX: " + self.editor.source.debugDescription)
                    }
                    self.check(self.editor.source == modified, "Undo restores the entire MDX file")
                    self.editor.undo.redo()
                    self.check(self.editor.source == "# New\n\nBody", "Redo replaces the whole document once")
                    self.editor.undo.undo()
                    self.check(self.app.flush(), "Save restored MDX")
                    self.testEmbeddedMedia()
                }
            }
        }
        app.follow("/" + file.wikiComponent)
    }

    private func testEmbeddedMedia() {
        let file = "Embeds.mdx"
        let audio = fm.fileExists(atPath: app.fixture.appendingPathComponent("Fixtures/clip.m4a").path)
        let content =
            "# Playback\n\n" + (audio ? "![[/Fixtures/clip.m4a#t=31,47|480]]\n\n" : "")
            + "![[https://example.com|360x160]]\n\n"
            + String(repeating: "![[/Attachments/Dispersion.svg|630x210]]\n\n", count: 25)
        do { try content.write(to: app.fixture.appendingPathComponent(file), atomically: true, encoding: .utf8) } catch
        {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.after(0.85) {
                let blocks = self.editor.model.blocks.filter { $0.kind == "embed" }
                let widgets = blocks.compactMap { self.editor.blockView(at: $0.start) as? EmbedWidget }
                self.check(widgets.count == (audio ? 27 : 26), "Repeated embeds have distinct native views")
                if audio {
                    let player = widgets.first?.preview?.content as? PlaybackView
                    self.check(
                        player?.start == 31 && player?.stop == 47 && player?.player.currentItem?.status == .readyToPlay,
                        "Inline audio ready with clip bounds")
                }
                self.check(
                    widgets.contains(where: { $0.preview?.awaitingWebConsent == true }),
                    "Web embed waits for an explicit click")
                let loaded = widgets.compactMap(\.preview)
                self.check(
                    !loaded.isEmpty && loaded.count < 12 && widgets.last?.preview == nil, "Defer off-screen media")
                self.snapshot("embeds")
                self.editor.scroll.contentView.scroll(
                    to: NSPoint(x: 0, y: max(0, self.editor.text.bounds.height - self.editor.scroll.contentSize.height))
                )
                self.editor.scroll.reflectScrolledClipView(self.editor.scroll.contentView)
                self.after(0.65) {
                    self.check(widgets.last?.preview?.content is ImageViewport, "Load the final image after scrolling")
                    self.check(widgets.dropFirst(audio ? 2 : 1).first?.preview == nil, "Release distant decoded images")
                    if let image = widgets.last {
                        image.resizeEmbed(by: NSSize(width: -30, height: 20), done: false)
                        image.resizeEmbed(by: NSSize(width: -30, height: 20), done: true)
                        self.check(
                            self.editor.source.contains("Dispersion.svg|600x230]]"),
                            "Persist resized image dimensions in Markdown")
                        self.editor.undo.undo()
                        self.check(self.editor.source == content, "Undo a complete resize gesture in one step")
                    }
                    guard let website = widgets.compactMap({ $0.preview?.content as? WebPreview }).first else {
                        self.check(false, "Find inline website")
                        self.testNewNote()
                        return
                    }
                    let browser = website.openSession()
                    self.check(
                        !browser.configuration.websiteDataStore.isPersistent, "Web embed uses a nonpersistent session")
                    browser.loadHTMLString(
                        "<html><head><title>Zirconia test</title></head><body><h1>Offline content</h1></body></html>",
                        baseURL: nil)
                    self.checkWebPage(browser, remaining: 60)
                }
            }
        }
        app.open(file)
    }

    private func checkWebPage(_ browser: WKWebView, remaining: Int) {
        if browser.title == "Zirconia test" && !browser.isLoading {
            browser.evaluateJavaScript("document.querySelector('h1').textContent") { value, _ in
                self.check(value as? String == "Offline content", "WebKit renders an offline page inside the embed")
                self.testDelayedEmbed()
            }
        } else if remaining == 0 {
            check(false, "Display WebKit document")
            testNewNote()
        } else {
            after(0.15) { self.checkWebPage(browser, remaining: remaining - 1) }
        }
    }

    private func testDelayedEmbed() {
        let note = "Incoming.md"
        let content = "# Waiting\n\n![[/Attachments/Late.svg|480x210]]\n"
        do { try content.write(to: app.fixture.appendingPathComponent(note), atomically: true, encoding: .utf8) } catch
        {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.after(0.4) {
                guard let block = self.editor.model.blocks.first,
                    let embed = self.editor.blockView(at: block.start) as? EmbedWidget
                else {
                    self.check(false, "Reserve slot for a missing file")
                    self.testNewNote()
                    return
                }
                self.check(embed.preview == nil && embed.frame.height == 128, "Show a placeholder for a missing file")
                do {
                    try self.fm.copyItem(
                        at: self.app.fixture.appendingPathComponent("Attachments/Dispersion.svg"),
                        to: self.app.fixture.appendingPathComponent("Attachments/Late.svg"))
                } catch {
                    self.check(false, error.localizedDescription)
                    self.finish()
                    return
                }
                self.after(1.8) {
                    self.check(
                        embed.preview?.content is ImageViewport && embed.frame.height == 210,
                        "Render an attachment that arrives after its note")
                    self.check(
                        self.editor.source == content && !self.app.edited,
                        "Resolving an embed leaves the note unchanged")
                    self.testTreeEdits { self.testDiagrams { self.testReplacement { self.testNewNote() } } }
                }
            }
        }
        app.open(note)
    }

    private func testNewNote() {
        app.didLoad = {
            self.app.didLoad = nil
            self.check(
                self.editor.source == "# Created\n\n"
                    && self.editor.sourceSelection.location == self.editor.source.units,
                "New note starts below its title")
            for c in "First line" {
                self.editor.text.insertText(String(c), replacementRange: self.editor.text.selectedRange())
            }
            self.check(self.editor.source == "# Created\n\nFirst line", "Type directly into new note")
            self.editor.undo.undo()
            self.check(self.editor.source == "# Created\n\n", "Undo consecutive key presses together")
            self.editor.undo.redo()
            self.check(self.editor.source == "# Created\n\nFirst line", "Redo a run of typing")
            self.testAttachmentImport()
        }
        app.create(in: "", proposed: "Created")
    }
    private func testAttachmentImport() {
        guard let scratch = app.scratch else {
            finish()
            return
        }
        let external = scratch.appendingPathComponent("Wave #1.svg")
        let original = app.fixture.appendingPathComponent("Attachments/Dispersion.svg")
        do { try fm.copyItem(at: original, to: external) } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.afterFileOperations = {
            let text = self.editor.source
            let first = self.app.fixture.appendingPathComponent("Attachments/Wave #1.svg")
            let second = self.app.fixture.appendingPathComponent("Attachments/Wave #1 2.svg")
            let input = try? Data(contentsOf: external)
            self.check(
                input != nil && (try? Data(contentsOf: first)) == input && (try? Data(contentsOf: second)) == input,
                "Stage imports and keep both duplicate file names")
            self.check(
                text.hasPrefix("# Created\n\nFirst line edited\n\n") && text.contains("![[/Attachments/Wave %231.svg]]")
                    && text.contains("![[/Attachments/Wave %231 2.svg]]"), "Keep text typed during asynchronous import")
            self.check(self.app.flush(), "Save imported file references")
            self.editor.undo.undo()
            self.check(
                self.editor.source == "# Created\n\nFirst line edited",
                "Undo an import without undoing concurrent typing")
            self.testPastedImage()
        }
        app.attach([.file(external), .file(external)])
        editor.text.insertText(" edited", replacementRange: editor.text.selectedRange())
    }
    private func testPastedImage() {
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else {
            check(false, "Create clipboard image")
            testPreviewSource()
            return
        }
        bitmap.setColor(NSColor(deviceRed: 0.44, green: 0.21, blue: 0.82, alpha: 1), atX: 3, y: 4)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard let png = bitmap.representation(using: .png, properties: [:]), board.setData(png, forType: .png) else {
            check(false, "Prepare private pasteboard")
            testPreviewSource()
            return
        }
        let original = editor.source
        app.afterFileOperations = {
            self.after(0.45) {
                guard let block = self.editor.model.blocks.first(where: { $0.kind == "embed" }),
                    let image = self.editor.blockView(at: block.start) as? EmbedWidget,
                    let vault = self.app.vault, let path = vault.resolve(block.target, from: self.app.current)
                else {
                    self.check(false, "Resolve pasted screenshot")
                    self.testPreviewSource()
                    return
                }
                let file = vault.url(path)
                let bytes = try? Data(contentsOf: file)
                self.check(
                    path.hasPrefix("Attachments/Pasted image ") && path.hasSuffix(".png") && bytes == png,
                    "Preserve original image bytes in the vault")
                self.check(image.preview?.content is ImageViewport, "Display the pasted image in Live mode")
                self.editor.undo.undo()
                self.check(
                    self.editor.source == original && self.fm.fileExists(atPath: file.path),
                    "Undo the pasted embed and keep its attachment")
                self.testPreviewSource()
            }
        }
        let accepted =
            editor.text.readablePasteboardTypes.contains(.png)
            && editor.text.readSelection(from: board, type: .png)
        check(accepted, "Accept a clipboard image without a file URL")
        if !accepted {
            app.afterFileOperations = nil
            testPreviewSource()
        }
    }
    private func testPreviewSource() {
        let file = "Attachments/Dispersion.svg"
        app.open(file)
        after(0.35) {
            self.check(
                self.app.file == nil && self.app.preview?.kind == .image && self.app.view.header.modeItem.isVisible,
                "Offer Live and Raw on an SVG")
            self.app.didLoad = {
                self.app.didLoad = nil
                let original = self.editor.source
                self.check(
                    self.app.file != nil && original.contains("<svg") && !self.editor.live,
                    "Open SVG as editable source")
                if self.app.file != nil {
                    self.editor.replace(
                        NSRange(location: 0, length: original.units), with: original + "\n<!-- Sample -->")
                    self.app.toggleEditorMode()
                }
                self.after(0.4) {
                    let saved = try? String(contentsOf: self.app.fixture.appendingPathComponent(file), encoding: .utf8)
                    self.check(
                        self.app.preview?.kind == .image && saved == original + "\n<!-- Sample -->",
                        "Save source before returning to the image preview")
                    self.testBinaryModel()
                }
            }
            self.app.toggleEditorMode()
        }
    }
    private func testBinaryModel() {
        var mesh = Data(count: 134)
        mesh[80] = 1
        mesh[110] = 128
        mesh[111] = 63
        mesh[126] = 128
        mesh[127] = 63
        let path = "Attachments/Test.stl"
        let url = app.fixture.appendingPathComponent(path)
        do { try mesh.write(to: url) } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.open(path)
        app.didLoad = {
            self.app.didLoad = nil
            self.after(0.4) {
                self.check(
                    self.app.file == nil && self.app.preview?.content is ModelView,
                    "Binary STL stays in the Metal viewer")
                let disk = try? Data(contentsOf: url)
                self.check(disk == mesh, "Binary model bytes unchanged")
                self.testLongLayout()
            }
        }
        app.toggleEditorMode()
    }
    private func testLongLayout() {
        let file = "Layout.md"
        let content = String(repeating: "An **important** sentence between paragraphs.\n\n", count: 500) + "Last word."
        do { try content.write(to: app.fixture.appendingPathComponent(file), atomically: true, encoding: .utf8) } catch
        {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.editor.focus(content.ns.range(of: "Last word."))
            self.after(0.4) {
                self.check(self.editor.scroll.documentVisibleRect.minY > 5000, "Scroll to last line of long Live note")
                self.check(
                    self.editor.source.slice(self.editor.sourceSelection) == "Last word.",
                    "Select text after deferred layout")
                self.testLargeFile()
            }
        }
        app.open(file)
    }
    private func testLargeFile() {
        let file = app.fixture.appendingPathComponent("Long.md")
        let content = String(repeating: "A long Markdown paragraph with **bold** text and 💎.\n", count: 21000)
        do { try content.write(to: file, atomically: true, encoding: .utf8) } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.didLoad = {
            self.app.didLoad = nil
            self.check(self.editor.large && !self.editor.live, "Large-note source mode")
            self.editor.focus(NSRange(location: content.units, length: 0))
            self.editor.text.insertText("End.", replacementRange: self.editor.text.selectedRange())
            self.check(self.editor.source == content + "End.", "Edit a large Unicode note without losing text")
            self.check(self.app.flush(), "Save large Markdown")
            self.testEmptyVault()
        }
        app.open("Long.md")
    }

    private func testEmptyVault() {
        guard let scratch = app.scratch else {
            finish()
            return
        }
        let empty = scratch.appendingPathComponent("Empty")
        do { try fm.createDirectory(at: empty, withIntermediateDirectories: true) } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        let thumbnail = try? FileIcon.thumbnail(from: app.fixture.appendingPathComponent("Attachments/Dispersion.svg"))
        app.nav.icons["Created.md"] = FileIcon(symbol: "pencil", color: "green", imagePNG: thumbnail)
        app.nav.icons["Fixtures"] = FileIcon(symbol: "🎵", color: "purple")
        app.favorite("Created.md")
        guard app.use(empty) else {
            check(false, "Open empty folder")
            finish()
            return
        }
        after(0.3) {
            self.check(
                self.app.current.isEmpty && self.editor.source.isEmpty,
                "Clear the previous note when opening a new folder")
            let files = try? self.fm.contentsOfDirectory(atPath: empty.path)
            self.check(files?.isEmpty == true, "Keep search index and preferences outside the vault")
            self.app.didLoad = {
                self.app.didLoad = nil
                self.check(
                    self.app.nav.icons["Created.md"]?.symbol == "pencil"
                        && thumbnail != nil && self.app.nav.icons["Created.md"]?.imagePNG == thumbnail
                        && self.app.nav.icons["Fixtures"]?.symbol == "🎵",
                    "Restore custom file and folder icons after reopening a vault")
                self.check(self.app.nav.favorites.contains("Created.md"), "Restore per-vault favorites")
                self.testTabs()
            }
            if !self.app.use(self.app.fixture, path: "Created.md") {
                self.check(false, "Reopen test folder")
                self.finish()
            }
        }
    }
    private func checkHeader(in workspace: Workspace) {
        let view = workspace.view
        workspace.window.contentView?.layoutSubtreeIfNeeded()
        let sidebar = workspace.nav
        let sidebarRect = sidebar.convert(sidebar.bounds, to: nil)
        let page = view.page.convert(view.page.bounds, to: nil)
        check(
            view.page.clipsToBounds && workspace.editor.scroll.contentView.clipsToBounds
                && !workspace.editor.scroll.automaticallyAdjustsContentInsets
                && max(page.maxY, sidebarRect.maxY) <= workspace.window.contentLayoutRect.maxY + 1,
            "Keep editor and sidebar carets inside the content area with or without tabs")
        check(
            workspace.window.contentViewController === view.split && view.split?.files.behavior != .sidebar
                && sidebar.superview === view.split?.sidebarGlass.content
                && view.split?.sidebarGlass.style == .regular && view.split?.sidebarGlass.tintColor == nil
                && view.split?.sidebarGlass.cornerRadius == 22 && sidebar.search.window === workspace.window
                && sidebarRect.minX >= WorkspaceSplit.gutter - 1 && sidebarRect.minY >= WorkspaceSplit.gutter - 1
                && sidebarRect.maxX + WorkspaceSplit.gutter <= view.convert(view.bounds, to: nil).minX + 1,
            "Inset one untinted native glass sidebar clear of the editor and window edges")
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        check(
            buttons.allSatisfy { type in
                guard let button = workspace.window.standardWindowButton(type) else { return false }
                return !sidebarRect.intersects(button.convert(button.bounds, to: nil))
            }, "Keep the sidebar content below all three window buttons")
        let formatting = view.toolbar.convert(view.toolbar.bounds, to: nil)
        let mode = view.mode.convert(view.mode.bounds, to: nil)
        check(
            workspace.window.toolbar === view.header.bar && workspace.window.titlebarAppearsTransparent
                && view.header.formatting.isVisible && formatting.height == FormattingLayout.height
                && formatting.maxY <= workspace.window.frame.height - 7
                && !view.header.formatting.isBordered && view.header.modeItem.isVisible && view.mode.isEnabled
                && view.header.sidebar.isVisible && view.header.brand.isVisible
                && view.back.isVisible && view.forward.isVisible && abs(formatting.midY - mode.midY) <= 2
                && formatting.maxX <= mode.minX
                && view.mode.trackingMode == .selectOne && view.mode.label(forSegment: 0) == "Live"
                && view.mode.label(forSegment: 1) == "Raw",
            "Keep formatting and the system Live/Raw control on one native toolbar row")
    }
    private func testTabs() {
        let old = editor.source
        let range = old.ns.range(of: "First line")
        editor.focus(range)
        guard performCommand("File", "New Tab"), let tab = app.manager.workspaces.last, tab !== app else {
            check(false, "Create a native tab through the File menu")
            testHistory()
            return
        }
        check(
            tab.current.isEmpty && tab.session === app.session && tab.window.tabGroup === app.window.tabGroup
                && tab.window.tabGroup?.windows.count == 2, "Create an empty tab in the same window and folder")
        tab.didLoad = {
            tab.didLoad = nil
            self.after(0.2) {
                self.checkHeader(in: tab)
                self.check(
                    tab.current == NotebookFixture.home && tab.window.tab.title == "The color of light"
                        && tab.editor !== self.editor && self.editor.source == old
                        && self.editor.sourceSelection == range,
                    "Open a different note without changing the first tab's selection")
                tab.window.performClose(nil)
                self.after(0.2) {
                    self.check(
                        self.app.manager.workspaces.count == 1 && self.app.current == "Created.md"
                            && self.app.window.isVisible,
                        "Close one tab and preserve the original editor")
                    self.testHistory()
                }
            }
        }
        tab.open(NotebookFixture.home)
    }
    private func testHistory() {
        guard let go = NSApp.mainMenu?.item(withTitle: "Go")?.submenu,
            let back = go.item(withTitle: "Back"), let forward = go.item(withTitle: "Forward"),
            let note = app.file?.url, let vault = app.vault
        else {
            check(false, "Find navigation commands and the reopened note")
            finish()
            return
        }
        check(
            !app.window.validateMenuItem(back) && !app.window.validateMenuItem(forward),
            "Switching vaults resets both Go commands")
        let original = editor.source
        let selected = original.ns.range(of: "First line")
        editor.focus(selected)
        let image = "Attachments/Dispersion.svg"
        let temporary = "Removed.svg"
        do {
            try fm.copyItem(at: vault.url(image), to: vault.url(temporary))
            app.open(temporary)
            app.open(image)
            try fm.removeItem(at: vault.url(temporary))
        } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        clickMouseButton(3)
        clickMouseButton(4)
        check(app.current == image, "Forward can interrupt an in-flight Back request")
        app.didLoad = {
            self.app.didLoad = nil
            self.check(
                self.app.current == "Created.md" && self.editor.sourceSelection == selected,
                "Back skips a deleted file and restores the note selection")
            self.check(
                !self.app.window.validateMenuItem(back) && self.app.window.validateMenuItem(forward),
                "Go commands match the remaining history")
            self.editor.replace(selected, with: "Pending edit")
            do {
                try "Changed elsewhere".write(to: note, atomically: true, encoding: .utf8)
                self.clickMouseButton(4)
                self.check(
                    self.app.edited && self.app.current == "Created.md" && self.app.view.forward.isEnabled,
                    "A save conflict preserves edits and the forward destination")
                try original.write(to: note, atomically: true, encoding: .utf8)
                self.clickMouseButton(4)
                let saved = try String(contentsOf: note, encoding: .utf8)
                self.check(
                    self.app.current == image && saved.contains("Pending edit") && !self.app.view.forward.isEnabled,
                    "Forward saves edits and visits the image exactly once")
            } catch { self.check(false, error.localizedDescription) }
            self.testWindows()
        }
        clickMouseButton(3)
    }
    func finish() {
        trace("\(checks-failures.count)/\(checks) checks passed")
        if !failures.isEmpty { trace("Failed: " + failures.joined(separator: ", ")) }
        try? log.write(to: directory.appendingPathComponent("checks.txt"), atomically: true, encoding: .utf8)
        _ = app.manager.prepareToQuit()
        app.window.orderOut(nil)
        if let scratch = app.scratch { try? fm.removeItem(at: scratch) }
        exit(failures.isEmpty ? 0 : 1)
    }
}
