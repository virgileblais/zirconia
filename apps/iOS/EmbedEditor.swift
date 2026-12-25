import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

struct EmbedEditor: View {
    let space: Workspace
    let buffer: NoteBuffer
    let block: Block
    @State private var width: String
    @State private var height: String
    @State private var start: String
    @State private var end: String
    @State private var warning: String?
    @State private var original: String

    init(space: Workspace, buffer: NoteBuffer, block: Block) {
        self.space = space
        self.buffer = buffer
        self.block = block
        _original = State(initialValue: buffer.source.slice(block.range))
        _width = State(initialValue: block.width > 0 ? String(block.width) : "")
        _height = State(initialValue: block.height > 0 ? String(block.height) : "")
        let media = MediaTarget(block.target)
        _start = State(initialValue: media.start.map { String($0) } ?? "")
        _end = State(initialValue: media.stop.map { String($0) } ?? "")
    }

    private var timed: Bool {
        let kind = FileKind(MediaTarget(block.target).file)
        return kind == .audio || kind == .video
    }
    var body: some View {
        Form {
            Section {
                LabeledContent("Width") { TextField("Fit note", text: $width).accessibilityIdentifier("embed.width") }
                LabeledContent("Height") {
                    TextField("Automatic", text: $height).accessibilityIdentifier("embed.height")
                }
                Button("Reset Size", systemImage: "arrow.counterclockwise") {
                    width = ""
                    height = ""
                }
            } header: {
                Text("Size in points")
            }
            // On iPad the floating number pad anchors above the field and
            // can cover Save, turning a confirmation tap into another digit.
            .keyboardType(UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad)
            if timed {
                Section {
                    LabeledContent("Start") { TextField("Beginning", text: $start) }
                    LabeledContent("End") { TextField("End of file", text: $end) }
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Use seconds or minutes and seconds, such as 1:15. Playback limits apply only to this embed.")
                }.keyboardType(.numbersAndPunctuation)
            }
            if let warning { Text(warning).foregroundStyle(.red) }
        }
        .multilineTextAlignment(.trailing)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Embed Settings")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", systemImage: "checkmark") { save() }.accessibilityIdentifier("embed.save")
            }
        }
    }

    private func points(_ text: String, maximum: Int) throws -> Int {
        if text.trimmed.isEmpty { return 0 }
        guard let amount = Int(text.trimmed), (0...maximum).contains(amount) else {
            throw AppError("Choose a size between 0 and \(maximum) points.")
        }
        return amount
    }

    private func save() {
        do {
            let markup = EmbedMarkup(block: block, original: original)
            let target = timed ? try markup.clippedTarget(start: start, end: end) : block.target
            let replacement = try markup.resized(
                width: points(width, maximum: 9999),
                height: points(height, maximum: 1600), destination: target)
            try space.update(markup, buffer: buffer, with: replacement)
            space.panel = nil
        } catch { warning = error.localizedDescription }
    }
}

extension Workspace {
    func update(_ markup: EmbedMarkup, buffer: NoteBuffer, with value: String) throws {
        guard active?.buffer === buffer, buffer.source.slice(markup.block.range) == markup.original else {
            throw AppError("The note changed. Reopen this embed to resize it.")
        }
        guard markup.original != value else { return }
        buffer.replace(markup.block.range, with: value, reveal: false)
    }
}

/// Enter this mode from the context menu so reading a note stays free of
/// permanent handles. Apply one Markdown edit when the gesture ends.
struct EmbedResize: View {
    let tab: NoteTab
    let space: Workspace
    let block: Block
    @Binding var editing: Bool
    @State private var size: CGSize?
    @State private var original: EmbedMarkup?

    var body: some View {
        GeometryReader { proxy in
            let current = size ?? proxy.size
            let width = Int(current.width)
            let height = Int(current.height)
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .frame(width: min(proxy.size.width, current.width), height: min(proxy.size.height, current.height))
            HStack {
                Text("\(width) × \(height)").font(.caption.monospacedDigit()).padding(.leading, 12)
                Button("Finish resizing", systemImage: "xmark") { editing = false }
                    .labelStyle(.iconOnly).frame(width: 36, height: 36)
            }.glassEffect().padding(6)
            Image(systemName: "arrow.down.right.and.arrow.up.left")
                .font(.callout.bold()).frame(width: 42, height: 42)
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
                .position(x: min(proxy.size.width, current.width) - 22, y: min(proxy.size.height, current.height) - 22)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .onChanged { value in
                            if original == nil, let buffer = tab.buffer {
                                original = EmbedMarkup(block: block, original: buffer.source.slice(block.range))
                            }
                            let audio = FileKind(MediaTarget(block.target).file) == .audio
                            size = CGSize(
                                width: min(9999, max(150, proxy.size.width + value.translation.width)),
                                height: audio ? 82 : min(1600, max(84, proxy.size.height + value.translation.height)))
                        }
                        .onEnded { _ in
                            editing = false
                            guard let buffer = tab.buffer, let original, let size else { return }
                            do {
                                try space.update(
                                    original, buffer: buffer,
                                    with: original.resized(width: Int(size.width), height: Int(size.height)))
                            } catch { space.error = error.localizedDescription }
                        })
        }
    }
}
