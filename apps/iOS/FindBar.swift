import SwiftUI
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

@MainActor @Observable final class FindSession {
    var visible = false
    var replacing = false
    var query = TextQuery(pattern: "")
    var replacement = ""
    var current: TextMatch?
    var message: String?
    var busy = false
    private var version = -1
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var queue = DispatchQueue(label: "Zirconia.find", qos: .userInitiated)

    func start(_ tab: NoteTab, replace: Bool) {
        guard let buffer = tab.buffer else { return }
        let selection = buffer.sourceSelection
        if !visible && selection.length > 0 && selection.length < 512 {
            query.pattern = buffer.source.slice(selection)
        }
        tab.focus?(false)
        replacing = replace
        visible = true
        run(tab)
    }
    func close(_ tab: NoteTab) {
        job?.cancel()
        busy = false
        visible = false
        tab.paint?(false)
    }
    func step(_ delta: Int, in tab: NoteTab) {
        if !visible { start(tab, replace: false) }
        guard let current, current.count > 0, tab.buffer?.revision == version else {
            run(tab)
            return
        }
        run(tab, index: (current.index + current.count + delta) % current.count)
    }

    func run(_ tab: NoteTab, index: Int? = nil, cursor: Int? = nil, substitute: Bool = false, all: Bool = false) {
        job?.cancel()
        guard let buffer = tab.buffer else { return }
        let selected = index ?? (substitute ? current?.index : nil)
        let offset = cursor ?? buffer.sourceSelection.location
        let source = buffer.source
        let revision = buffer.revision
        let pattern = query
        let value = substitute ? replacement : nil
        if substitute && revision != version {
            run(tab)
            return
        }
        message = nil
        current = nil
        busy = false
        if pattern.pattern.isEmpty {
            tab.paint?(false)
            return
        }
        busy = true
        job = Task { [weak self, weak tab, weak buffer, queue] in
            do {
                if !substitute && selected == nil { try await Task.sleep(for: .milliseconds(80)) }
                let hit = try await queue.perform {
                    try pattern.match(in: source, cursor: offset, index: selected, replacing: value, all: all)
                }
                guard let self, let tab, let buffer, !Task.isCancelled, tab.buffer === buffer else { return }
                self.busy = false
                guard revision == buffer.revision else {
                    self.run(tab)
                    return
                }
                if hit.count == 0 {
                    self.message = "No matches"
                    tab.paint?(false)
                    return
                }
                if let text = hit.replacement {
                    if !source.slice(hit.range).utf8.elementsEqual(text.utf8) {
                        buffer.replace(hit.range, with: text, reveal: false)
                    }
                    if all {
                        self.message = "Replaced \(hit.count.formatted())"
                        tab.paint?(false)
                    } else {
                        self.run(tab, cursor: hit.start + text.units + (hit.range.length == 0 ? 1 : 0))
                    }
                } else {
                    self.version = revision
                    self.current = hit
                    tab.select(hit.range)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.busy = false
                self?.message = error.localizedDescription
            }
        }
    }
}

struct SearchOptions: View {
    @Binding var query: TextQuery
    var body: some View {
        Picker("Match", selection: $query.mode) {
            ForEach(TextQuery.Mode.allCases, id: \.rawValue) { mode in
                Text(mode.rawValue.capitalized).tag(mode)
            }
        }
        Toggle("Match Case", systemImage: "textformat", isOn: $query.caseSensitive)
        Toggle("Whole Words", systemImage: "text.word.spacing", isOn: $query.wholeWord)
    }
}

struct FindBar: View {
    let tab: NoteTab
    @Bindable var session: FindSession
    @FocusState private var focused: Bool
    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Menu {
                    SearchOptions(query: $session.query)
                    Toggle("Replace", systemImage: "arrow.triangle.2.circlepath", isOn: $session.replacing)
                } label: {
                    Image(systemName: "magnifyingglass.circle.fill").frame(width: 36, height: 42)
                }
                .accessibilityLabel("Find Options")
                TextField(session.query.mode.hint, text: $session.query.pattern).focused($focused)
                    .accessibilityIdentifier("find.query").submitLabel(.search)
                    .onSubmit { session.step(1, in: tab) }
                if session.busy { ProgressView().controlSize(.small) }
                if let match = session.current {
                    Text("\(match.index + 1)/\(match.count)").font(.caption.monospacedDigit()).foregroundStyle(
                        .secondary
                    )
                    .accessibilityIdentifier("find.count")
                }
                Group {
                    Button {
                        session.step(-1, in: tab)
                    } label: {
                        Image(systemName: "chevron.up").frame(width: 30, height: 42)
                    }
                    .accessibilityLabel("Previous Match")
                    Button {
                        session.step(1, in: tab)
                    } label: {
                        Image(systemName: "chevron.down").frame(width: 30, height: 42)
                    }
                    .accessibilityLabel("Next Match")
                }.disabled(session.current == nil)
                Button {
                    session.close(tab)
                } label: {
                    Image(systemName: "xmark").frame(width: 36, height: 42)
                }
                .accessibilityLabel("Close Find").keyboardShortcut(.cancelAction)
            }
            if session.replacing {
                Divider()
                HStack {
                    TextField("Replace with", text: $session.replacement)
                        .accessibilityIdentifier("find.replacement")
                        .onSubmit { session.run(tab, substitute: true) }
                    Group {
                        Button("Replace") { session.run(tab, substitute: true) }
                        Button("All") { session.run(tab, substitute: true, all: true) }.accessibilityLabel(
                            "Replace All")
                    }.disabled(session.current == nil).buttonStyle(.bordered).controlSize(.small)
                }.padding(.horizontal, 9).frame(minHeight: 44)
            }
            if let message = session.message {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3).padding(.bottom, 6)
            }
        }.textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
            .frame(maxWidth: 680).padding(.horizontal, 10).padding(.vertical, 4)
            .onChange(of: session.query) { _, _ in session.run(tab) }
            .onAppear { focused = true }
    }
}
