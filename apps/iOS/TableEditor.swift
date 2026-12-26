import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

struct TableEditor: View {
    let space: Workspace
    @Bindable var grid: GridSession
    @State private var deleting = false
    @ScaledMetric(relativeTo: .body) private var entryHeight = 44.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    grid.focus = true
                    grid.selectAll = true
                } label: {
                    Text(grid.label).monospacedDigit().font(.subheadline.weight(.semibold)).lineLimit(1)
                        .frame(minWidth: 45)
                }
                .accessibilityLabel("Edit \(grid.label)").accessibilityIdentifier("grid.edit")
                Divider().frame(height: 25)
                GridInput(grid: grid).frame(maxWidth: .infinity).frame(height: max(44, entryHeight))
                if grid.focus || grid.dirty {
                    Button("Cancel Edit", systemImage: "xmark") { grid.cancel() }.accessibilityIdentifier("grid.cancel")
                    Button("Apply Edit", systemImage: "checkmark") {
                        if grid.commit() { grid.focus = false }
                    }.accessibilityIdentifier("grid.commit")
                } else {
                    Button("Edit Value", systemImage: "pencil") {
                        grid.focus = true
                        grid.selectAll = true
                    }
                }
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal, 14).padding(.vertical, 4)
            Divider()
            TableSurface(
                sheet: grid.sheet, editor: grid, sizing: grid.sizing, selection: grid.selection, reveal: grid.reveal
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if grid.rows == 0 {
                Button("Add First Row", systemImage: "plus") { grid.apply("row") }.buttonStyle(.glass).padding()
            }
            if grid.extending || grid.moving {
                Text(grid.moving ? "Tap a destination for the selection." : "Tap the opposite corner of the range.")
                    .font(.footnote).foregroundStyle(.secondary).padding(8)
            }
            actions.padding(.vertical, 8).padding(.horizontal, 10)
        }
        .background(Color(uiColor: .page))
        .navigationTitle("Table \(grid.number)")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done", systemImage: "checkmark") { finish() }.accessibilityIdentifier("grid.done")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward") { grid.history(redo: false) }
                    .disabled(!grid.canUndo).accessibilityIdentifier("grid.undo")
                Button("Redo", systemImage: "arrow.uturn.forward") { grid.history(redo: true) }
                    .disabled(!grid.canRedo).accessibilityIdentifier("grid.redo")
                Menu("Table Actions", systemImage: "ellipsis") {
                    contents
                }.accessibilityIdentifier("grid.actions")
            }
        }
        .onDisappear { grid.rememberSizes() }
        .interactiveDismissDisabled(grid.dirty)
        .overlay { if grid.fitting { ProgressView("Fitting table…").padding().glassEffect() } }
        .onChange(of: grid.exit) { _, value in if value { finish() } }
        .onChange(of: grid.removed) { _, removed in if removed { space.panel = nil } }
        .onChange(of: grid.tab.buffer.map(ObjectIdentifier.init)) { _, id in
            if id != ObjectIdentifier(grid.buffer) {
                grid.error = "This note changed. Copy your edit before leaving the table."
            }
        }
        .sheet(isPresented: $grid.rule) { RuleEditor(grid: grid).presentationDetents([.medium, .large]) }
        .alert("Table", isPresented: Binding(get: { grid.error != nil }, set: { if !$0 { grid.error = nil } })) {
            Button("OK") { grid.error = nil }
        } message: {
            Text(grid.error ?? "")
        }
        .confirmationDialog("Delete this table?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete Table", role: .destructive) { grid.remove() }
        }
        .overlay(alignment: .top) {
            if let message = grid.message {
                Text(message).font(.footnote).padding(12).glassEffect().padding(.top, 52).allowsHitTesting(false)
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(1.3))
                        if !Task.isCancelled { grid.message = nil }
                    }
            }
        }
    }

    private func finish(source: Bool = false) {
        guard grid.commit() else { return }
        space.panel = nil
        if source {
            grid.tab.select(NSRange(location: grid.start, length: 0), edit: true)
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if grid.focus {
                tool("Previous Cell", "arrow.left.to.line") { grid.advance(.backtab) }
                tool("Next Cell", "arrow.right.to.line") { grid.advance(.tab) }.accessibilityIdentifier("grid.next")
                tool("Add Row Below", "return") { grid.advance(.enter) }
                tool("Insert Formula", "function") {
                    if !grid.draft.hasPrefix("=") { grid.draft = "=" + grid.draft }
                    grid.focus = true
                }
                tool("Dismiss Keyboard", "keyboard.chevron.compact.down") { if grid.commit() { grid.focus = false } }
            } else {
                tool("Edit Cell", "pencil") {
                    grid.focus = true
                    grid.selectAll = true
                }
                tool("Select Range", "rectangle.dashed", on: grid.extending) {
                    grid.extending.toggle()
                    grid.moving = false
                }.disabled(grid.selectedArea == nil).accessibilityIdentifier("grid.range")
                tool("Move Selection", "arrow.up.and.down.and.arrow.left.and.right", on: grid.moving) {
                    grid.moving.toggle()
                    grid.extending = false
                }.accessibilityIdentifier("grid.move")
                Menu {
                    rows
                } label: {
                    icon("Row", "rectangle.split.1x2")
                }.accessibilityIdentifier("grid.rows")
                Menu {
                    columns
                } label: {
                    icon("Column", "rectangle.split.2x1")
                }.accessibilityIdentifier("grid.columns")
                Menu {
                    clipboard
                } label: {
                    icon("Clipboard", "doc.on.clipboard")
                }.accessibilityIdentifier("grid.clipboard")
            }
        }
        .labelStyle(.iconOnly).padding(.horizontal, 5).frame(maxWidth: 580).glassEffect()
    }
    private func icon(_ title: String, _ name: String) -> some View {
        Label(title, systemImage: name).font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
    }
    private func tool(_ title: String, _ name: String, on: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            icon(title, name).background(on ? Color.accentColor.opacity(0.14) : .clear, in: .capsule)
        }
    }
    @ViewBuilder private var contents: some View {
        Section { clipboard }
        if grid.selectedArea != nil {
            Section {
                Button("Fill Down", systemImage: "arrow.down.to.line") { grid.apply("fill") }
                Button("Fill Right", systemImage: "arrow.right.to.line") { grid.apply("fillRight") }
                Button("Clear Cells", systemImage: "eraser", role: .destructive) { grid.remove() }
            }
        }
        Menu("Row", systemImage: "rectangle.split.1x2") { rows }
        Menu("Column", systemImage: "rectangle.split.2x1") { columns }
        Button("Fit Table to Contents", systemImage: "arrow.up.left.and.arrow.down.right") { grid.fit() }
        Button("Edit Markdown", systemImage: "chevron.left.forwardslash.chevron.right") { finish(source: true) }
    }
    @ViewBuilder private var clipboard: some View {
        Button("Cut", systemImage: "scissors") { grid.copy(cut: true) }
        Button("Copy", systemImage: "doc.on.doc") { grid.copy(cut: false) }
        Button("Paste", systemImage: "doc.on.clipboard") { grid.paste() }
        Button("Copy Link", systemImage: "link") { grid.copyLink() }
    }
    @ViewBuilder private var rows: some View {
        if grid.rows == 0 {
            Button("Insert Row", systemImage: "plus") { grid.apply("row") }
        } else {
            Button("Name Row", systemImage: "pencil") { grid.select(row: grid.row, col: -1, edit: true) }
            Button("Fit Row to Contents", systemImage: "arrow.up.and.down") { grid.fit(.row(grid.row)) }
            Button("Insert Row Above", systemImage: "arrow.up") { grid.apply("insertRow") }
            Button("Insert Row Below", systemImage: "arrow.down") { grid.apply("insertRow", row: grid.row + 1) }
            Button("Delete Row", systemImage: "trash", role: .destructive) { grid.apply("deleteRow") }
        }
    }
    @ViewBuilder private var columns: some View {
        Button("Rename Column", systemImage: "pencil") { grid.select(row: -1, col: grid.col, edit: true) }
        Button("Fit Column to Contents", systemImage: "arrow.left.and.right") { grid.fit(.column(grid.col)) }
        if grid.rows > 1 {
            Button("Sort Ascending", systemImage: "arrow.up") { grid.apply("sort") }
            Button("Sort Descending", systemImage: "arrow.down") { grid.apply("sort", value: "desc") }
        }
        Button("Conditional Formatting", systemImage: "paintpalette") { grid.rule = true }
        if grid.sheet.rules.contains(where: { $0.col == grid.col }) {
            Button("Clear Formatting Rules", systemImage: "eraser") { grid.apply("clear") }
        }
        Button("Insert Column Left", systemImage: "arrow.left") { grid.apply("insertColumn") }
        Button("Insert Column Right", systemImage: "arrow.right") {
            if grid.col + 1 == grid.cols { grid.apply("column") } else { grid.apply("insertColumn", col: grid.col + 1) }
        }
        Button("Delete Column", systemImage: "trash", role: .destructive) {
            if grid.cols == 1 {
                grid.select(row: -1, col: 0)
                deleting = true
            } else {
                grid.apply("deleteColumn")
            }
        }
    }
}

private struct RuleEditor: View {
    let grid: GridSession
    @State private var comparison = ">="
    @State private var threshold = "10"
    @State private var color = "green"
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Column \(NoteAnchor.column(grid.col))") {
                    Picker("Condition", selection: $comparison) {
                        ForEach([">=", ">", "<=", "<", "=", "!="], id: \.self) { Text($0) }
                    }
                    LabeledContent("Number") {
                        TextField("Value", text: $threshold).keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing).accessibilityIdentifier("grid.threshold")
                    }
                    Picker("Color", selection: $color) {
                        ForEach(["green", "teal", "blue", "purple", "pink", "red", "orange", "yellow"], id: \.self) {
                            name in
                            Label(name.capitalized, systemImage: "circle.fill").tint(Color(uiColor: .named(name)))
                        }
                    }
                }
            }
            .navigationTitle("Conditional Formatting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        grid.apply("format", value: threshold.trimmed, op: comparison, color: color)
                        dismiss()
                    }.disabled(Double(threshold.trimmed)?.isFinite != true)
                }
            }
        }
    }
}
