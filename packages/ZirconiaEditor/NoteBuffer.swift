import Foundation
import ZirconiaCore
import ZirconiaShared

/// One session's source, independent of text layout and of other windows.
/// The owner schedules parsing after typing and installs the result on its own thread.
package final class NoteBuffer: MarkdownEditing {
    private struct Delta {
        var offset: Int
        var before, after: String
        var cost: Int { before.utf8.count + after.utf8.count }
    }
    private struct Edit {
        var deltas: [Delta]
        var before, after: NSRange
        var typingUntil: TimeInterval
        var previousCount: Int
    }

    package private(set) var source: String
    package let markdown: Bool
    package private(set) var model: Markdown
    package private(set) var positions: LineIndex
    package private(set) var revision = 0
    package private(set) var parsed = 0
    package var sourceSelection = NSRange(location: 0, length: 0)
    package var wrappingSelection: NSRange { sourceSelection }
    package var folded = Set<Int>()
    package var changed: ((_ reveal: Bool, _ typing: Bool) -> Void)?
    private var journal = [Edit]()
    private var cursor = 0
    private var cost = 0
    private var hasAnswers: Bool
    package var undoDepth: Int { cursor }
    package func endTyping() { if cursor > 0 { journal[cursor - 1].typingUntil = 0 } }
    package var canUndo: Bool { cursor > 0 }
    package var canRedo: Bool { cursor < journal.count }
    package var large: Bool { source.utf8.count > PreparedSource.liveLimit }
    package var commandModel: Markdown {
        if parsed != revision { finishParsing() }
        return model
    }

    package init(_ text: String, markdown: Bool, prepared: PreparedSource? = nil) {
        let input = prepared ?? PreparedSource(text, markdown: markdown)
        source = text
        self.markdown = markdown
        model = input.model
        positions = input.lines
        hasAnswers = model.spans.contains { $0.kind == "mathResult" }
    }

    private func apply(_ delta: Delta, reversing: Bool = false) {
        let range = NSRange(location: delta.offset, length: (reversing ? delta.after : delta.before).units)
        let value = reversing ? delta.before : delta.after
        folded = Set(
            folded.compactMap { position -> Int? in
                if range.includes(position) { return nil }
                return position < range.end ? position : position + value.units - range.length
            })
        positions.replace(range, with: value)
        source = source.replacing(range, with: value)
        revision += 1
    }

    package func replace(_ range: NSRange, with value: String, select: NSRange? = nil, reveal: Bool = true) {
        edit(range, value, select, reveal, false)
    }

    package func type(_ range: NSRange, text: String, selection: NSRange? = nil) {
        edit(range, text, selection, false, true)
    }

    package func type(_ patches: [TextPatch], selection: NSRange) {
        guard let first = patches.first else { return }
        edit(first.range, first.text, selection, false, true, rest: patches.dropFirst())
    }

    private func edit(
        _ range: NSRange, _ value: String, _ select: NSRange?, _ reveal: Bool, _ typing: Bool,
        rest: ArraySlice<TextPatch> = []
    ) {
        guard range == range.clamped(to: source.units), !value.utf8.contains(0) else { return }
        var length = source.units + value.units - range.length
        for patch in rest {
            guard patch.range == patch.range.clamped(to: length), !patch.text.utf8.contains(0) else { return }
            length += patch.text.units - patch.range.length
        }
        let step = Delta(offset: range.location, before: source.slice(range), after: value)
        let now = ProcessInfo.processInfo.systemUptime
        let single = typing && rest.isEmpty && value.units <= 16 && value.count == 1 && !value.contains("\n")
        let deadline = single ? now + 1.1 : 0
        let next = (select ?? NSRange(location: range.location + value.units, length: 0))
            .clamped(to: length)
        if cursor < journal.count {
            for edit in journal[cursor...] { for delta in edit.deltas { cost -= delta.cost } }
            journal.removeSubrange(cursor...)
        }
        if single, range.length == 0, cursor > 0, journal[cursor - 1].typingUntil > now,
            journal[cursor - 1].after == range, journal[cursor - 1].deltas.count == 1,
            journal[cursor - 1].deltas[0].after.units < 256
        {
            journal[cursor - 1].deltas[0].after += value
            journal[cursor - 1].after = next
            journal[cursor - 1].typingUntil = deadline
        } else {
            journal.append(
                Edit(
                    deltas: [step], before: sourceSelection, after: next, typingUntil: deadline,
                    previousCount: journal.last?.deltas.count ?? 0))
            cursor += 1
        }
        cost += step.cost
        apply(step)
        for patch in rest {
            let extra = Delta(offset: patch.range.location, before: source.slice(patch.range), after: patch.text)
            journal[cursor - 1].deltas.append(extra)
            cost += extra.cost
            apply(extra)
        }
        while cursor > 1 && (cost > 16 * 1024 * 1024 || cursor > 500) {
            for delta in journal.removeFirst().deltas { cost -= delta.cost }
            cursor -= 1
        }
        sourceSelection = next
        if !typing || large || !markdown { finishParsing() }
        changed?(reveal, typing)
    }

    package func undo() {
        guard canUndo else { return }
        cursor -= 1
        let edit = journal[cursor]
        for delta in edit.deltas.reversed() { apply(delta, reversing: true) }
        sourceSelection = edit.before.clamped(to: source.units)
        // An earlier input may never have been parsed before the following one.
        finishParsing()
        changed?(true, false)
    }

    package func redo() {
        guard canRedo else { return }
        // Remove any answers first produced while undoing the following input.
        if cursor > 0 { restoreDerivedValues(at: cursor - 1, keeping: journal[cursor].previousCount) }
        let edit = journal[cursor]
        cursor += 1
        for delta in edit.deltas { apply(delta) }
        sourceSelection = edit.after.clamped(to: source.units)
        finishParsing()
        changed?(true, false)
    }

    private func restoreDerivedValues(at index: Int, keeping count: Int) {
        while journal[index].deltas.count > count {
            let delta = journal[index].deltas.removeLast()
            cost -= delta.cost
            apply(delta, reversing: true)
        }
    }

    package func finishParsing() {
        guard parsed != revision else { return }
        let document = markdown && !large ? try? Markdown.parse(source) : nil
        install(document ?? Markdown(), revision: revision)
    }

    @discardableResult
    package func install(_ document: Markdown, revision stamp: Int) -> Bool {
        guard stamp == revision, parsed != revision else { return false }
        model = document
        parsed = revision
        hasAnswers = model.spans.contains { $0.kind == "mathResult" }
        guard hasAnswers, cursor > 0 else { return false }
        let old = source.ns
        let changes = model.spans.filter {
            $0.kind == "mathResult" && $0.end <= old.length && old.substring(with: $0.range) != $0.arg
        }
        guard !changes.isEmpty else { return false }
        let edit = cursor - 1
        for span in changes.reversed() {
            let step = Delta(offset: span.start, before: old.substring(with: span.range), after: span.arg)
            func moved(_ position: Int) -> Int {
                if position <= span.start { return position }
                if position < span.end { return span.start + min(position - span.start, span.arg.units) }
                return position + span.arg.units - span.range.length
            }
            let low = moved(sourceSelection.location)
            sourceSelection = NSRange(location: low, length: moved(sourceSelection.end) - low)
            apply(step)
            journal[edit].deltas.append(step)
            cost += step.cost
        }
        journal[edit].typingUntil = 0
        model = (try? Markdown.parse(source)) ?? Markdown()
        parsed = revision
        return true
    }

    package var answer: String? {
        guard sourceSelection.length == 0, parsed == revision else { return nil }
        return model.spans.first { $0.kind == "mathSuggestion" && $0.end == sourceSelection.location }?.arg
    }

    @discardableResult package func acceptAnswer() -> Bool {
        finishParsing()
        guard let answer else { return false }
        replace(sourceSelection, with: answer + "<!--calc-->")
        return true
    }

    package func toggleTask(_ range: NSRange) {
        guard range.length >= 3 else { return }
        let marker = NSRange(location: range.end - 3, length: 3)
        let flag = source.slice(marker)
        guard ["[ ]", "[x]", "[X]"].contains(flag) else { return }
        replace(marker, with: flag == "[ ]" ? "[x]" : "[ ]", select: sourceSelection, reveal: false)
    }
}
