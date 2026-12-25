import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

struct Diagram: View {
    let source: String
    @Environment(\.colorScheme) private var appearance
    @State private var image: UIImage?
    @State private var message: String?
    @State private var ticket: UUID?
    var body: some View {
        let dark = appearance == .dark
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("Mermaid diagram").accessibilityIdentifier("diagram.preview")
            } else if let message {
                Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(6).padding(12)
            } else {
                ProgressView("Rendering diagram…").font(.caption)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: (dark ? "D" : "L") + source) {
            cancel()
            message = nil
            if image != nil { try? await Task.sleep(for: .milliseconds(240)) }
            guard !Task.isCancelled else { return }
            let id = UUID()
            ticket = id
            DiagramRenderer.shared.request(id, source: source, dark: dark) { result in
                guard ticket == id else { return }
                ticket = nil
                switch result {
                case .success(let graphic): image = graphic
                case .failure(let error):
                    image = nil
                    message = error.localizedDescription
                }
            }
        }.onDisappear { cancel() }
    }
    private func cancel() {
        if let ticket { DiagramRenderer.shared.cancel(ticket) }
        ticket = nil
    }
}

struct DiagramEditor: View {
    let space: Workspace
    let buffer: NoteBuffer
    let block: Block
    @State private var source: String
    private let original: String
    init(space: Workspace, buffer: NoteBuffer, block: Block) {
        self.space = space
        self.buffer = buffer
        self.block = block
        original = buffer.source.slice(block.range)
        _source = State(initialValue: block.target)
    }
    var body: some View {
        VStack(spacing: 0) {
            Diagram(source: source).padding().frame(minHeight: 90, maxHeight: 330)
            Divider()
            TextEditor(text: $source).font(.system(.body, design: .monospaced))
                .autocorrectionDisabled().textInputAutocapitalization(.never).padding(.horizontal)
                .accessibilityIdentifier("diagram.text")
        }.navigationTitle("Mermaid Diagram")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        space.panel = nil
                        guard buffer.source.slice(block.range) == original, space.active?.buffer === buffer else {
                            space.error = "The note changed. Open the diagram again."
                            return
                        }
                        buffer.replace(block.range, with: DiagramFence.wrap(source, original: original), reveal: false)
                    }.disabled(source == block.target).accessibilityIdentifier("diagram.save")
                }
            }
    }
}
