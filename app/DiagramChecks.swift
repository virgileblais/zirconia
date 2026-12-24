import AppKit

extension Verification {
    func testDiagrams(_ done: @escaping () -> Void) {
        let source = "flowchart LR\n    A[Capture] --> B{Review}\n    B --> C[Publish]"
        let sequence = "sequenceDiagram\n    Alice->>Bob: Morning\n    Bob-->>Alice: Hello"
        let renderer = DiagramRenderer.shared
        func render(_ input: String, dark: Bool, name: String) {
            renderer.request(UUID(), source: input, dark: dark) { result in
                do {
                    let image = try result.get()
                    let rep = image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
                    guard let png = rep?.representation(using: .png, properties: [:]) else { throw AppError("No PNG") }
                    try png.write(to: self.directory.appendingPathComponent(name + ".png"))
                    self.check(
                        image.size.width > 0 && image.size.height > 0 && png.count > 1500, "Render offline \(name)")
                } catch {
                    self.check(false, "Render \(name) — \(error.localizedDescription)")
                }
            }
        }
        render(source, dark: false, name: "flowchart")
        render(sequence, dark: true, name: "sequence")
        render("classDiagram\n   Vehicle <|-- Bicycle\n   Vehicle : +move()", dark: false, name: "classes")
        renderer.request(UUID(), source: "invalid diagram input", dark: false) { result in
            if case .failure(let error) = result {
                self.check(!error.localizedDescription.isEmpty, "Return syntax errors to the diagram editor")
            } else {
                self.check(false, "Reject malformed Mermaid")
            }
            self.embeddedDiagram(source: source, changed: sequence, done)
        }
    }
    private func embeddedDiagram(source: String, changed: String, _ done: @escaping () -> Void) {
        let original =
            "# Project flow\n\n~~~~Mermaid\n\(source)\n~~~~\n\nThe team reviews each note before publishing.\n"
        let path = "Project flow.mdx"
        let editor = app.editor
        do { try original.write(to: app.fixture.appendingPathComponent(path), atomically: true, encoding: .utf8) } catch
        {
            check(false, error.localizedDescription)
            finish()
            return
        }
        let nested = DiagramFence.wrap("flowchart LR\n```")
        check(
            nested.hasPrefix("````mermaid") && nested.hasSuffix("````"),
            "Lengthen the fence when its contents could close it")
        app.didLoad = {
            self.app.didLoad = nil
            self.app.setLive(true)
            self.after(0.65) {
                guard let block = editor.model.blocks.first(where: { $0.kind == "mermaid" }),
                    let diagram = editor.blockView(at: block.start) as? DiagramWidget
                else {
                    self.check(false, "Show an embedded diagram in MDX")
                    done()
                    return
                }
                self.snapshot("diagram")
                self.check(
                    diagram.preview.rendered && !editor.text.string.contains("flowchart LR"),
                    "Show the diagram in place of its Markdown source")
                guard let sheet = diagram.openEditor() else {
                    self.check(false, "Open diagram editor")
                    done()
                    return
                }
                let code = sheet.code
                self.check(code.string == source, "Edit only the fenced source")
                code.insertText(
                    "invalid diagram input", replacementRange: NSRange(location: 0, length: code.string.units))
                self.after(0.65) {
                    self.check(
                        sheet.preview.failure != nil && editor.source == original,
                        "Keep invalid input in the editor while showing its error")
                    code.insertText(changed, replacementRange: NSRange(location: 0, length: code.string.units))
                    self.after(0.65) {
                        self.check(
                            sheet.preview.rendered && sheet.preview.failure == nil,
                            "Refresh the diagram as the source changes")
                        if let bitmap = sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds) {
                            sheet.cacheDisplay(in: sheet.bounds, to: bitmap)
                            try? bitmap.representation(using: .png, properties: [:])?.write(
                                to: self.directory.appendingPathComponent("diagram-editor.png"))
                        }
                        sheet.done.performClick(nil)
                        self.after(0.45) {
                            self.check(
                                editor.source == original.replacingOccurrences(of: source, with: changed),
                                "Preserve the original fence and surrounding note")
                            editor.undo.undo()
                            self.check(editor.source == original, "Undo a diagram edit in one operation")
                            self.app.setLive(false)
                            self.check(editor.text.string == original, "Round-trip diagram source through Raw")
                            self.app.setLive(true)
                            self.check(
                                self.performCommand("Format", "Insert Mermaid Diagram…"),
                                "Open the diagram editor through Format")
                            (self.app.window.attachedSheet?.contentView as? DiagramEditor)?.cancel.performClick(nil)
                            self.after(0.4) {
                                self.check(
                                    editor.source == original && self.app.window.attachedSheet == nil,
                                    "Cancel insertion without modifying the note")
                                self.testDiagramConflict(path: path, block: block.start, draft: changed, done)
                            }
                        }
                    }
                }
            }
        }
        app.open(path)
    }

    private func testDiagramConflict(path: String, block: Int, draft: String, _ done: @escaping () -> Void) {
        let editor = app.editor
        guard let widget = editor.blockView(at: block) as? DiagramWidget, let sheet = widget.openEditor() else {
            check(false, "Reopen the diagram before an external change")
            finish()
            return
        }
        sheet.code.insertText(draft, replacementRange: NSRange(location: 0, length: sheet.code.string.units))
        let updated = "# Project flow\n\nAnother tab removed the diagram.\n"
        do {
            try Data(updated.utf8).write(to: app.fixture.appendingPathComponent(path), options: .atomic)
        } catch {
            check(false, error.localizedDescription)
            finish()
            return
        }
        app.checkExternalChange()
        eventually("Reload an external change while editing a diagram", editor.source == updated && self.app.loaded) {
            sheet.done.performClick(nil)
            self.check(
                self.app.window.attachedSheet?.contentView === sheet && sheet.code.string == draft
                    && sheet.done.title == "Copy Draft" && editor.source == updated,
                "Preserve a detached diagram draft without overwriting the newer note")
            sheet.cancel.performClick(nil)
            self.after(0.35) {
                self.app.view.toolbar.buttons[.mermaid]?.performClick(nil)
                guard let insertion = self.app.window.attachedSheet?.contentView as? DiagramEditor else {
                    self.check(false, "Open a new diagram for insertion")
                    self.finish()
                    return
                }
                let initial = insertion.code.string
                editor.replace(NSRange(location: updated.units, length: 0), with: "New text\n")
                insertion.done.performClick(nil)
                self.check(
                    insertion.code.string == initial && insertion.done.title == "Copy Draft"
                        && editor.source == updated + "New text\n",
                    "Keep a new diagram draft when its insertion range goes stale")
                insertion.cancel.performClick(nil)
                self.after(0.35, done)
            }
        }
    }
}
