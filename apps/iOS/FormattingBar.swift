import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

extension FormattingTool {
    static var defaults: String { standard.map(\.rawValue).joined(separator: ",") }
    static func decode(_ value: String) -> [Self] {
        let previous =
            "text,bold,italic,list,link,highlight,attachment,separator,table,quote,callout,code,strike,"
            + "font,textColor,subscriptText,superscript,divider,mermaid,codeBlock,width"
        return value == previous ? standard : restore(value.components(separatedBy: ","))
    }
}

struct FormattingBar: View {
    let space: Workspace
    let tab: NoteTab
    let buffer: NoteBuffer
    @AppStorage("formattingOrder") private var order = FormattingTool.defaults
    @AppStorage("formattingVisible") private var visible = true
    var body: some View {
        let assist = tab.suggestions
        GlassEffectContainer(spacing: 8) {
            if assist.visible {
                HStack(spacing: 4) {
                    if let value = assist.answer {
                        Button {
                            assist.accept(buffer)
                        } label: {
                            Label(value, systemImage: "equal.circle").font(.body.monospacedDigit().weight(.semibold))
                                .frame(minWidth: 64, minHeight: 44)
                        }.accessibilityLabel("Accept \(value)").accessibilityIdentifier("answer")
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal) {
                                HStack(spacing: 4) {
                                    ForEach(assist.entries.indices, id: \.self) { i in
                                        let item = assist.entries[i]
                                        Button {
                                            assist.accept(buffer, index: i)
                                        } label: {
                                            Label(item.title, systemImage: FileKind(item.path).symbol)
                                                .lineLimit(1).font(.callout).padding(.horizontal, 12).frame(height: 38)
                                                .background(
                                                    assist.choice == i ? Color.accentColor.opacity(0.15) : .clear,
                                                    in: Capsule())
                                        }.id(i).accessibilityIdentifier("suggest." + item.path)
                                    }
                                }
                            }.scrollIndicators(.hidden)
                                .onChange(of: assist.choice) { _, i in proxy.scrollTo(i) }
                        }
                    }
                    Button("Dismiss", systemImage: "xmark") { assist.clear(buffer) }
                        .labelStyle(.iconOnly).frame(width: 38, height: 44).foregroundStyle(.secondary)
                }.padding(.horizontal, 6).glassEffect()
            } else if visible {
                HStack(spacing: 5) {
                    Button {
                        space.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Undo").accessibilityIdentifier("writing.undo")
                    .disabled(!tab.hasUndo).glassEffect(.regular.interactive())
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(Array(FormattingTool.decode(order).enumerated()), id: \.offset) { _, item in
                                ToolButton(item: item, space: space, buffer: buffer)
                            }
                            Menu {
                                FormatMenu(space: space, buffer: buffer)
                            } label: {
                                Image(systemName: "ellipsis").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("All Tools")
                        }.padding(.horizontal, 4)
                    }.scrollIndicators(.hidden).glassEffect()
                }
            }
        }
        .font(.system(size: 17, weight: .medium))
        .tint(Color(uiColor: .ink))
        .frame(maxWidth: 800).padding(.horizontal, 10).padding(.vertical, 5)
    }
}

struct ToolButton: View {
    let item: FormattingTool
    let space: Workspace
    let buffer: NoteBuffer
    var inMenu = false
    @ViewBuilder var glyph: some View {
        if inMenu {
            Label(item.title, systemImage: item.symbol)
        } else if item == .text {
            HStack(spacing: 4) {
                Text("Text").font(.system(size: 16, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 9).frame(height: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore).accessibilityLabel(item.title)
        } else if item == .textColor {
            VStack(spacing: 1) {
                Text("A").font(.system(size: 16, weight: .semibold))
                Capsule().fill(Color(uiColor: space.lastTextColor.map { UIColor.named($0) } ?? .ink))
                    .frame(width: 17, height: 3)
            }.frame(width: 44, height: 44).contentShape(Rectangle()).accessibilityLabel(item.title)
        } else {
            Image(systemName: item.symbol).frame(width: 44, height: 44)
                .contentShape(Rectangle()).accessibilityLabel(item.title)
        }
    }
    var body: some View {
        switch item {
        case .separator: Divider().frame(height: 22).padding(.horizontal, 6)
        case .spacer: Color.clear.frame(width: 28, height: 1)
        case .text:
            Menu {
                Button("Paragraph", systemImage: "text.alignleft") { buffer.prefix("") }
                ForEach(1...6, id: \.self) { level in
                    Button("Heading \(level)") { buffer.prefix(String(repeating: "#", count: level) + " ") }
                }
            } label: {
                glyph
            }.accessibilityIdentifier("format.text")
        case .list:
            Menu {
                Button("Bulleted List", systemImage: "list.bullet") { buffer.prefix("- ") }
                Button("Numbered List", systemImage: "list.number") { buffer.prefix("1. ") }
                Button("Task List", systemImage: "checklist") { buffer.prefix("- [ ] ") }
                Divider()
                Button("Indent", systemImage: "increase.indent") { _ = buffer.indentList(outdent: false) }
                Button("Outdent", systemImage: "decrease.indent") { _ = buffer.indentList(outdent: true) }
            } label: {
                glyph
            }
        case .highlight:
            Menu {
                ForEach(UIColor.colors, id: \.self) { name in
                    Button {
                        buffer.highlight(name)
                    } label: {
                        Label(name.capitalized, systemImage: "circle.fill")
                    }.tint(Color(uiColor: .named(name)))
                }
                Button("Custom Color", systemImage: "eyedropper") { space.panel = .color(true) }
                Button("Remove Highlight", systemImage: "eraser") { buffer.highlight(nil) }
            } label: {
                glyph
            } primaryAction: {
                buffer.highlight()
            }
        case .attachment:
            Menu {
                Button("Embed Link", systemImage: "link") { space.panel = .link(true) }
                Button("Choose from Files", systemImage: "folder") { space.pickAttachments() }
            } label: {
                glyph
            }
        default:
            Button {
                space.format(item)
            } label: {
                glyph
            }.accessibilityIdentifier("format." + item.rawValue)
        }
    }
}

struct FormatMenu: View {
    let space: Workspace
    let buffer: NoteBuffer
    @AppStorage("formattingVisible") private var visible = true
    var body: some View {
        Section {
            ForEach(
                [
                    FormattingTool.text, .list, .quote, .bold, .italic, .underline, .highlight, .strike, .code, .font,
                    .textColor, .superscript, .subscriptText, .width,
                ], id: \.rawValue
            ) { item in
                ToolButton(item: item, space: space, buffer: buffer, inMenu: true)
            }
        }
        Section("Insert") {
            ForEach(
                [FormattingTool.link, .attachment, .table, .callout, .divider, .mermaid, .codeBlock], id: \.rawValue
            ) { item in
                ToolButton(item: item, space: space, buffer: buffer, inMenu: true)
            }
        }
        Section {
            Toggle("Formatting Bar", systemImage: "textformat", isOn: $visible)
            Button("Customize Toolbar", systemImage: "slider.horizontal.3") { space.panel = .customize }
        }
    }
}

struct CustomizeBar: View {
    @AppStorage("formattingOrder") private var order = FormattingTool.defaults
    private var current: [FormattingTool] { FormattingTool.decode(order) }
    private func save(_ items: [FormattingTool]) { order = items.map(\.rawValue).joined(separator: ",") }
    var body: some View {
        List {
            Section("Formatting Bar") {
                ForEach(Array(current.enumerated()), id: \.offset) { _, tool in
                    Label(tool.title, systemImage: tool.symbol)
                }
                .onMove { source, target in
                    var items = current
                    items.move(fromOffsets: source, toOffset: target)
                    save(items)
                }
                .onDelete { source in
                    var items = current
                    items.remove(atOffsets: source)
                    save(items)
                }
            }
            Section("Add Tools") {
                ForEach(FormattingTool.allCases.filter { $0.isLayoutItem || !current.contains($0) }, id: \.rawValue) {
                    tool in
                    Button {
                        save(current + [tool])
                    } label: {
                        HStack {
                            Label(tool.title, systemImage: tool.symbol)
                            Spacer()
                            Image(systemName: "plus.circle.fill")
                        }
                    }
                }
            }
            Button("Restore Defaults") { order = FormattingTool.defaults }
        }
        .navigationTitle("Customize Toolbar")
        .environment(\.editMode, .constant(.active))
    }
}
