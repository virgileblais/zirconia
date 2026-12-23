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
        renderer.request(UUID(), source: "invalid diagram input", dark: false) { result in
            if case .failure(let error) = result {
                self.check(!error.localizedDescription.isEmpty, "Return syntax errors to the diagram editor")
            } else {
                self.check(false, "Reject malformed Mermaid")
            }
            done()
        }
    }
}
