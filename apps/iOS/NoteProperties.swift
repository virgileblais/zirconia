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
    let label: String
    var text: String
    var message: String?

    init(_ field: Property, key: Bool, header: String) {
        self.header = header
        self.field = field
        self.key = key
        label = key ? "Property Name" : FrontmatterItem(field, header: header.ns).key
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
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ForEach(header.fields, id: \.start) { field in
            let item = FrontmatterItem(field, header: header.source.ns)
            if active, let draft = tab.propertyDraft, draft.field.start == field.start {
                PropertyInput(tab: tab, draft: draft).id(ObjectIdentifier(draft))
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
}

/// When the software keyboard leaves very little vertical space, keep the
/// controls on the same line as the field. Cancel must remain reachable.
private struct PropertyInput: View {
    let tab: NoteTab
    @Bindable var draft: PropertyDraft
    var compact = false
    @FocusState private var focused: Bool

    var body: some View {
        let multiline = !draft.key && (draft.field.complex || draft.edit.text.contains("\n"))
        let layout =
            compact
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
        VStack(alignment: .leading, spacing: 5) {
            layout {
                Text(draft.label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .lineLimit(compact ? 1 : nil)
                    .frame(maxWidth: compact ? 110 : nil, alignment: .leading)
                TextField(draft.label, text: $draft.text, axis: multiline ? .vertical : .horizontal)
                    .lineLimit(1...(compact ? 2 : 6))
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
                HStack(spacing: 12) {
                    Button {
                        tab.propertyDraft = nil
                    } label: {
                        Text("Cancel").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("property.cancel")
                    if !compact { Spacer() }
                    Button {
                        tab.finishProperty()
                    } label: {
                        Text("Save").bold().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("property.save")
                }
                .buttonStyle(.borderless)
                .fixedSize(horizontal: compact, vertical: false)
            }
            if let message = draft.message {
                Text(message).font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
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
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var expanded = false
    @State private var contentHeight: CGFloat = 200

    var body: some View {
        GeometryReader { size in
            let header = tab.live && !tab.find.visible ? tab.properties : nil
            let compactDraft = verticalSize == .compact && header != nil && space.panel == nil ? tab.propertyDraft : nil
            let rail = size.size.width >= 700 && compactDraft == nil
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let draft = compactDraft {
                        PropertyInput(tab: tab, draft: draft, compact: true)
                            .id(ObjectIdentifier(draft))
                            .padding(.horizontal, 16).padding(.vertical, 4)
                            .glassEffect(in: .rect(cornerRadius: 22))
                            .padding(.horizontal, 16).padding(.top, 6)
                    } else if !rail, let header, !tab.editing {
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
