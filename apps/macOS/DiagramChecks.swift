import AppKit
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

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
                self.check(!error.localizedDescription.isEmpty, "Show syntax errors in the inline diagram")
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
                diagram.onSource?()
                self.check(
                    self.app.window.attachedSheet == nil && editor.text.string.contains(source)
                        && editor.sourceSelection.location == original.ns.range(of: source).location,
                    "Open Mermaid in the document at the first line of its source")
                editor.replace(original.ns.range(of: source), with: changed)
                let updated = original.replacingOccurrences(of: source, with: changed)
                self.check(editor.source == updated, "Retain fence metadata and surrounding Markdown")
                editor.focus(NSRange(location: updated.units, length: 0))
                self.after(0.65) {
                    let newWidget = editor.blockView(at: block.start) as? DiagramWidget
                    self.check(newWidget?.preview.rendered == true, "Render after leaving the edited block")
                    editor.undo.undo()
                    self.check(editor.source == original, "Undo an inline Mermaid change")
                    self.app.setLive(false)
                    self.check(editor.text.string == original, "Round-trip Mermaid through Raw")
                    self.app.setLive(true)
                    editor.focus(NSRange(location: original.units, length: 0))
                    self.check(self.performCommand("Format", "Insert Mermaid Diagram"), "Insert a diagram inline")
                    self.check(
                        self.app.window.attachedSheet == nil
                            && editor.source.slice(editor.sourceSelection).hasPrefix("flowchart LR"),
                        "Select the starter syntax without opening another editor")
                    editor.undo.undo()
                    self.check(editor.source == original, "Undo insertion in one step")
                    done()
                }
            }
        }
        app.open(path)
    }
}
