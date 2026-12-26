import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

struct LinkPicker: View {
    let space: Workspace
    let tab: NoteTab
    let embed: Bool
    @State private var query = ""
    @State private var label = ""
    @State private var lookup = Lookup()
    @FocusState private var focused: Bool
    var body: some View {
        List {
            Section {
                TextField("File, heading, or URL", text: $query).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().focused($focused).accessibilityIdentifier("link.target")
                    .onSubmit { insert(lookup.rows.first) }
                if !embed { TextField("Display text", text: $label) }
            }
            if let vault = tab.book.vault {
                Section(query.isEmpty ? "Recent" : "Matches") {
                    ForEach(lookup.rows, id: \.path) { item in
                        Button {
                            insert(item)
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(item.title)
                                    if !item.path.parentPath.isEmpty {
                                        Text(item.path.parentPath).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            } icon: {
                                Image(systemName: FileKind(item.path).symbol)
                            }
                        }
                    }
                }.onChange(of: query, initial: true) { _, value in
                    let prefix = value.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                    lookup.names.search(
                        String(prefix).trimmingCharacters(in: CharacterSet(charactersIn: "/")), vault: vault,
                        scope: .names)
                }
            }
        }.navigationTitle(embed ? "Embed" : "Insert Link")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert", systemImage: "checkmark") { insert(nil) }.disabled(query.trimmed.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .onAppear {
                if let buffer = tab.buffer { label = buffer.source.slice(buffer.sourceSelection) }
                focused = true
            }
    }
    private func insert(_ item: Entry?) {
        var target = query
        if let item {
            target = "/" + item.path.wikiComponent
            if let start = query.firstIndex(of: "#") { target += String(query[start...]) }
        }
        guard !target.trimmed.isEmpty else { return }
        space.panel = nil
        tab.insertLink(target, label: label.isEmpty ? (item?.title ?? "") : label, embed: embed)
    }
}

struct FontList: View {
    let space: Workspace
    let buffer: NoteBuffer
    @State private var query = ""
    private let faces = UIFont.familyNames.sorted().flatMap { UIFont.fontNames(forFamilyName: $0).sorted() }
    var body: some View {
        List {
            Button("Use Default Font", systemImage: "arrow.counterclockwise") { apply(nil) }
            ForEach(faces.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { name in
                Button {
                    apply(name)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                        Text("Light through glass").font(.custom(name, size: 20)).foregroundStyle(.primary)
                    }
                }
            }
        }.navigationTitle("Font").searchable(text: $query, prompt: "Search fonts")
    }
    func apply(_ name: String?) {
        buffer.fontFace(name)
        space.panel = nil
    }
}

extension UIColor {
    var rgbString: String {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: nil)
        let channel: (CGFloat) -> Int = { min(255, max(0, Int(($0 * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", channel(r), channel(g), channel(b))
    }
}

struct InkPicker: View {
    let space: Workspace
    let buffer: NoteBuffer
    let highlight: Bool
    @State private var custom = Color.blue
    let swatches = [
        "#82502A", "#AB2439", "#D04687", "#8657C6", "#4067C7", "#107780", "#198252", "#62758C", "#202428", "#EBEFF2",
    ]
    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                    ForEach(swatches, id: \.self) { color in
                        Button {
                            apply(color)
                        } label: {
                            Circle().fill(Color(uiColor: .named(color))).frame(width: 40, height: 40)
                        }.buttonStyle(.plain).accessibilityLabel(color)
                    }
                }.padding(.vertical, 8)
                ColorPicker("Custom Color", selection: $custom, supportsOpacity: false)
            }
            Button(highlight ? "Remove Highlight" : "Use Default Color", systemImage: "eraser") { apply(nil) }
        }.navigationTitle(highlight ? "Highlight" : "Text Color")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", systemImage: "checkmark") { apply(UIColor(custom).rgbString) }
                }
            }
    }
    func apply(_ value: String?) {
        if highlight {
            buffer.highlight(value)
        } else {
            buffer.textColor(value)
            space.lastTextColor = value
        }
        space.panel = nil
    }
}

struct CalloutPicker: View {
    let space: Workspace
    let buffer: NoteBuffer
    var block: Block?
    @State private var title = "Note"
    @State private var message = ""
    @State private var icon = "lightbulb.fill"
    @State private var tint = "crystal"
    var body: some View {
        Form {
            Section {
                TextField("Title", text: $title)
                TextField("Message", text: $message, axis: .vertical).lineLimit(3...10)
            }
            Section {
                HStack {
                    if UIImage(systemName: icon) != nil {
                        Image(systemName: icon).foregroundStyle(Color(uiColor: .named(tint)))
                    } else {
                        Text(String(icon.prefix(1)))
                    }
                    TextField("Symbol or emoji", text: $icon).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                TextField("Color name or hex", text: $tint).textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    ForEach(["crystal", "blue", "green", "orange", "pink", "purple"], id: \.self) { color in
                        Button {
                            tint = color
                        } label: {
                            Circle().fill(Color(uiColor: .named(color))).frame(height: 32)
                                .overlay { if tint == color { Image(systemName: "checkmark").foregroundStyle(.white) } }
                        }.buttonStyle(.plain).accessibilityLabel(color)
                    }
                }
            }
        }
        .navigationTitle("Callout")
        .onAppear {
            if let block {
                title = block.label
                icon = block.icon
                tint = block.color
                message = block.target
            } else {
                message = buffer.source.slice(buffer.sourceSelection)
            }
        }.toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") {
                    let type =
                        block.map {
                            String(buffer.source.slice($0.range).dropFirst(4).prefix { $0 != "|" && $0 != "]" })
                        } ?? "note"
                    let body = message.replacingOccurrences(of: "\n", with: "\n> ")
                    let text = "> [!\(type)|\(icon)|\(tint)] \(title)\n> \(body)"
                    if let block {
                        buffer.replace(block.range, with: text, reveal: false)
                    } else {
                        buffer.insertBlock(text)
                    }
                    space.panel = nil
                }.disabled(title.trimmed.isEmpty || (icon + tint).contains(where: { "|\n]".contains($0) }))
            }
        }
    }
}
