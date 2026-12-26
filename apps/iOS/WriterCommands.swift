import SwiftUI
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared
import ZirconiaStorage

extension NoteBuffer {
    @discardableResult
    func insertBlock(_ text: String, at target: NSRange? = nil) -> NSRange {
        let range = target ?? sourceSelection
        let left = source.ns.substring(to: range.location)
        let right = source.ns.substring(from: range.end)
        let start = left.isEmpty || left.hasSuffix("\n\n") ? "" : left.hasSuffix("\n") ? "\n" : "\n\n"
        let end = right.hasPrefix("\n\n") ? "" : right.hasPrefix("\n") ? "\n" : "\n\n"
        let replacement = start + text + end
        var selection: NSRange?
        if target != nil && range != sourceSelection {
            if sourceSelection.end <= range.location {
                selection = sourceSelection
            } else if sourceSelection.location >= range.end {
                selection = NSRange(
                    location: sourceSelection.location + replacement.units - range.length,
                    length: sourceSelection.length)
            }
        }
        replace(range, with: replacement, select: selection)
        return NSRange(location: range.location + start.units, length: text.units)
    }
}

extension NoteTab {
    func fold(_ all: Bool? = nil) {
        guard let buffer else { return }
        let headings = buffer.commandModel.headings.filter { $0.end > $0.body }
        if let all {
            buffer.folded = all ? Set(headings.map(\.start)) : []
        } else if let heading = headings.last(where: {
            $0.start <= buffer.sourceSelection.location && buffer.sourceSelection.location <= $0.end
        }) {
            if !buffer.folded.insert(heading.start).inserted { buffer.folded.remove(heading.start) }
        }
        if let folded = headings.first(where: {
            buffer.folded.contains($0.start) && $0.body <= buffer.sourceSelection.location
                && buffer.sourceSelection.location <= $0.end
        }) {
            buffer.sourceSelection = NSRange(location: folded.start, length: 0)
        }
        paint?(true)
    }

    func copyLink(block: Bool = false) {
        guard let buffer else { return }
        let model = buffer.commandModel
        let selection = buffer.sourceSelection
        UIPasteboard.general.string =
            block
            ? NoteAnchor.blockLink(path: path, source: buffer.source, at: selection.location, model: model)
            : NoteAnchor.link(
                path: path, source: buffer.source, selection: selection, model: model, positions: buffer.positions)
    }

    func attach(_ items: [IncomingAttachment]) {
        guard let vault = book.vault, let buffer else {
            error = "Open the containing folder to save attachments."
            return
        }
        let initial = buffer.sourceSelection
        let stamp = buffer.revision
        let scopes = items.compactMap { item -> FileScope? in
            if case .file(let url) = item { return FileScope(url) }
            return nil
        }
        Task {
            defer { withExtendedLifetime(scopes) {} }
            do {
                let paths = try await DispatchQueue.documents.perform {
                    try items.map { try AttachmentStore.store($0, into: vault) }
                }
                book.schedule(paths)
                guard self.buffer === buffer else {
                    error = "The files were saved in Attachments."
                    return
                }
                let target =
                    stamp == buffer.revision ? initial : NSRange(location: buffer.sourceSelection.end, length: 0)
                buffer.insertBlock(paths.map { "![[/\($0.wikiComponent)]]" }.joined(separator: "\n\n"), at: target)
            } catch { self.error = error.localizedDescription }
        }
    }

    func insertLink(_ target: String, label: String, embed: Bool) {
        guard let buffer, !target.trimmed.isEmpty else { return }
        let alias = label.replacingOccurrences(of: "]", with: "").replacingOccurrences(of: "\n", with: " ")
        let suffix = embed || alias.isEmpty ? "" : "|" + alias
        let link = "[[" + target.trimmed + suffix + "]]"
        if embed { buffer.insertBlock("!" + link) } else { buffer.replace(buffer.sourceSelection, with: link) }
        focus?(true)
    }
}

extension Workspace {
    func followAtCursor() {
        guard let buffer = active?.buffer else { return }
        let here = buffer.sourceSelection.location
        if let link = buffer.commandModel.links.first(where: { $0.start <= here && here <= $0.end }) {
            follow(link.target)
        } else {
            error = "Place the cursor on a link to open it."
        }
    }
    func format(_ tool: FormattingTool) {
        guard let tab = active, let buffer = tab.buffer else { return }
        let chosen = buffer.source.slice(buffer.sourceSelection)
        let tick = String(UnicodeScalar(96))
        switch tool {
        case .bold: buffer.wrap("**")
        case .italic: buffer.wrap("*")
        case .underline: buffer.wrap("<u>", "</u>")
        case .strike: buffer.wrap("~~")
        case .code: buffer.wrap(tick, placeholder: "code")
        case .superscript: buffer.wrap("^")
        case .subscriptText: buffer.wrap("~")
        case .highlight: buffer.highlight()
        case .quote: buffer.prefix("> ")
        case .list: buffer.prefix("- [ ] ")
        case .divider: buffer.insertBlock("---")
        case .table:
            buffer.insertBlock(
                "| Item | Quantity | Price | Total |\n| --- | ---: | ---: | ---: |\n| Example | 2 | 15 | =B1*C1 |\n| | | | =B2*C2 |"
            )
        case .codeBlock, .mermaid:
            let body = chosen.isEmpty ? (tool == .mermaid ? "flowchart LR\n    A[Idea] --> B[Note]" : "code") : chosen
            let fence = String(repeating: tick, count: 3)
            let result = DiagramFence.wrap(body, original: tool == .mermaid ? nil : fence + "\n" + fence)
            let inserted = buffer.insertBlock(result)
            tab.select(NSRange(location: inserted.location + result.line(at: 0).length, length: body.units), edit: true)
        case .width: tab.wide.toggle()
        case .link: panel = .link(false)
        case .attachment: panel = .link(true)
        case .callout: panel = .callout
        case .font: panel = .font
        case .textColor: panel = .color(false)
        case .text: buffer.prefix("")
        case .separator, .spacer: break
        }
    }
}

@MainActor @Observable final class Suggestions {
    private let lookup = FileSearch(limit: 5, delay: 0.045)
    var entries = [Entry]()
    var answer: String?
    var choice = 0
    private var draft: LinkDraft?
    private var dismissed: (Int, NSRange)?
    var visible: Bool { answer != nil || !entries.isEmpty }
    init() {
        lookup.onChange = { [weak self] in
            guard let self else { return }
            self.choice = 0
            self.entries = self.lookup.matches
        }
    }
    func update(_ tab: NoteTab) {
        guard let buffer = tab.buffer, tab.editing, buffer.sourceSelection.length == 0,
            buffer.markdown, !buffer.large
        else {
            clear()
            return
        }
        if let dismissed, dismissed.0 == buffer.revision, dismissed.1 == buffer.sourceSelection { return }
        dismissed = nil
        answer = buffer.answer
        if let vault = tab.book.vault, let link = LinkDraft(buffer.source, caret: buffer.sourceSelection.location) {
            draft = link
            lookup.search(link.query, vault: vault, scope: .names)
        } else {
            lookup.discard()
            draft = nil
        }
    }
    func clear(_ buffer: NoteBuffer? = nil) {
        if let buffer { dismissed = (buffer.revision, buffer.sourceSelection) }
        lookup.discard()
        draft = nil
        answer = nil
        entries = []
        choice = 0
    }
    func move(_ step: Int) {
        guard !entries.isEmpty else { return }
        choice = (choice + step + entries.count) % entries.count
    }
    @discardableResult func accept(_ buffer: NoteBuffer, index: Int? = nil) -> Bool {
        if answer != nil {
            clear()
            return buffer.acceptAnswer()
        }
        let i = index ?? choice
        guard entries.indices.contains(i), let draft,
            let current = LinkDraft(buffer.source, caret: buffer.sourceSelection.location),
            draft.range == current.range, draft.query == current.query
        else { return false }
        let text = current.link(to: entries[i])
        clear()
        buffer.replace(current.range, with: text)
        return true
    }
}
