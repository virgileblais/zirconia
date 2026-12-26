import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

/// Keep property rows independent of body keystrokes and the editor viewport.
struct PropertyHeader {
    let source: String
    let fields: [Property]
}

// Keep a stable binding until SwiftUI has removed the field and finished
// dismissing the keyboard, even after the tab drops its draft.
@MainActor @Observable final class PropertyDraft {
    let header: String
    let field: Property
    let key: Bool
    let edit: FrontmatterEdit
    var text: String
    var message: String?

    init(_ field: Property, key: Bool, header: String) {
        self.header = header
        self.field = field
        self.key = key
        edit = FrontmatterEdit(header: header, field: field, key: key)
        text = edit.text
    }
}

extension NoteTab {
    func refreshProperties() {
        guard let buffer, buffer.parsed == buffer.revision, !buffer.model.fields.isEmpty,
            let block = buffer.model.blocks.first, block.start == 0, block.kind == "meta"
        else {
            properties = nil
            return
        }
        let header = buffer.source.slice(block.range)
        guard properties?.source.utf8.elementsEqual(header.utf8) != true else { return }
        properties = PropertyHeader(source: header, fields: buffer.model.fields)
    }

    func beginProperty(_ field: Property, key: Bool, in header: PropertyHeader) {
        guard finishProperty(), properties?.source.utf8.elementsEqual(header.source.utf8) == true else { return }
        focus?(false)
        propertyDraft = PropertyDraft(field, key: key, header: header.source)
    }

    @discardableResult
    func finishProperty() -> Bool {
        guard let draft = propertyDraft else { return true }
        do {
            guard let buffer, buffer.source.utf8.starts(with: draft.header.utf8) else {
                throw AppError("The properties changed while you were editing. Cancel and open the field again.")
            }
            let change = try draft.edit.patch(draft.text)
            propertyDraft = nil
            if let change {
                var selection = buffer.sourceSelection
                if selection.location >= change.range.end {
                    selection.location += change.text.units - change.range.length
                }
                buffer.replace(change.range, with: change.text, select: selection, reveal: false)
            }
            return true
        } catch {
            propertyDraft?.message = error.localizedDescription
            return false
        }
    }
}

/// The Live card and File Details share an editor and the same source patch.
struct PropertyRows: View {
    let tab: NoteTab
    let header: PropertyHeader
    var stacked = false
    var active = true
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ForEach(header.fields, id: \.start) { field in
            let item = FrontmatterItem(field, header: header.source.ns)
            if active, let draft = tab.propertyDraft, draft.field.start == field.start {
                input(draft, item: item).id(ObjectIdentifier(draft))
            } else {
                let vertical = stacked || typeSize.isAccessibilitySize || field.complex
                let layout =
                    vertical
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                    : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                layout {
                    part(item.key, field: field, key: true)
                        .font(vertical ? .caption.weight(.medium) : .body)
                        .foregroundStyle(vertical ? Color.secondary : Color.primary)
                    if !vertical { Spacer(minLength: 0) }
                    part(item.value, field: field, key: false)
                        .foregroundStyle(item.isTag ? Color.accentColor : vertical ? Color.primary : .secondary)
                        .multilineTextAlignment(vertical ? .leading : .trailing)
                }
                .frame(maxWidth: .infinity, minHeight: stacked ? 44 : 30, alignment: .leading)
            }
        }
    }

    private func part(_ value: String, field: Property, key: Bool) -> some View {
        let action = key ? "Edit Name" : "Edit Value"
        return Text(value.isEmpty ? "—" : value)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle().inset(by: -5))
            .onTapGesture(count: 2) { tab.beginProperty(field, key: key, in: header) }
            .contextMenu {
                Button(action, systemImage: "pencil") { tab.beginProperty(field, key: key, in: header) }
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = value }
            }
            .accessibilityIdentifier((key ? "property.name." : "property.value.") + field.key)
            .accessibilityHint(key ? "Double-tap to edit the name" : "Double-tap to edit the value")
            .accessibilityAction(named: Text(action)) { tab.beginProperty(field, key: key, in: header) }
    }

    private func input(_ draft: PropertyDraft, item: FrontmatterItem) -> some View {
        @Bindable var draft = draft
        let label = draft.key ? "Property Name" : item.key
        let multiline = !draft.key && (draft.field.complex || draft.edit.text.contains("\n"))
        return VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            TextField(label, text: $draft.text, axis: multiline ? .vertical : .horizontal)
                .lineLimit(1...6)
                .textFieldStyle(.roundedBorder)
                .font(multiline ? .callout.monospaced() : .body)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focused)
                .submitLabel(multiline ? .return : .done)
                .onAppear { focused = true }
                .onSubmit { tab.finishProperty() }
                .onKeyPress(.escape) {
                    tab.propertyDraft = nil
                    return .handled
                }
                .accessibilityIdentifier("property.input")
            if let message = draft.message {
                Text(message).font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { tab.propertyDraft = nil }.accessibilityIdentifier("property.cancel")
                Spacer()
                Button("Save") { tab.finishProperty() }.bold().accessibilityIdentifier("property.save")
            }.buttonStyle(.borderless).frame(minHeight: 36)
        }
        .onChange(of: focused) { _, now in
            if !now && tab.propertyDraft === draft && !tab.finishProperty() { focused = true }
        }
    }
}

/// Use a rail when there is room for it. On a phone the same rows expand
/// above the note, leaving the editor and its selection mounted throughout.
struct LiveDocument: View {
    let space: Workspace
    let tab: NoteTab
    let buffer: NoteBuffer
    let points: Double
    @State private var expanded = false
    @State private var contentHeight: CGFloat = 200

    var body: some View {
        GeometryReader { size in
            let rail = size.size.width >= 700
            let header = tab.live && !tab.find.visible ? tab.properties : nil
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if !rail, let header, !tab.editing {
                        card(header, rail: false, height: max(120, size.size.height * 0.42))
                            .padding(.horizontal, 16).padding(.top, 6)
                    }
                    NoteEditor(space: space, tab: tab, buffer: buffer, points: points)
                }
                if rail, let header {
                    card(header, rail: true, height: size.size.height - 84)
                        .frame(width: min(268, size.size.width * 0.27))
                        .padding(.trailing, 16).padding(.top, 12)
                }
            }
        }
    }

    private func card(_ header: PropertyHeader, rail: Bool, height: CGFloat) -> some View {
        let open = rail || expanded || (space.panel == nil && tab.propertyDraft != nil)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                guard tab.finishProperty() else { return }
                if rail { space.panel = .info } else { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Label("Properties", systemImage: "list.bullet.rectangle")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(header.fields.count.formatted()).font(.caption.monospacedDigit())
                    Image(systemName: rail ? "info.circle" : open ? "chevron.up" : "chevron.down")
                        .font(rail ? .callout : .caption.weight(.semibold))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary).buttonStyle(.plain)
            .accessibilityIdentifier("properties.toggle")
            .accessibilityValue(rail ? "File Details" : open ? "Expanded" : "Collapsed")
            if open {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        PropertyRows(tab: tab, header: header, stacked: rail, active: space.panel == nil)
                    }
                    .font(.subheadline)
                    .padding(.vertical, 10)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.height
                    } action: {
                        contentHeight = $0
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: max(0, min(height, contentHeight)))
            }
        }
        .padding(.horizontal, 16)
        .glassEffect(in: .rect(cornerRadius: 22))
        .accessibilityHidden(space.panel != nil)
    }
}
