import Foundation
import ZirconiaCore
import ZirconiaShared

private let listMarker = try! NSRegularExpression(
    pattern: #"^([ \t]*)(?:[-+*]|[0-9]{1,9}[.)])(?:[ \t]+(?:\[[xX ]\](?:[ \t]+|$))?|$)"#)

private let inlineKinds = [
    "**": "bold", "*": "italic", "__": "bold", "_": "italic", "~~": "strike",
    "^": "sup", "~": "sub", "<u>": "underline", "==": "highlight", "`": "code",
]

private struct ListPiece {
    let selected: NSRange
    var range: NSRange
    var body: String
    var matches: Bool
    var before = ""
    var after = ""
}

extension SelectionFormatting {
    /// A selection can start inside one style and end outside it. Leave
    /// the unpaired delimiter between runs, just like the list markers.
    fileprivate func listSlices(_ lines: [NSRange], in text: NSString, applying kind: String) -> [NSRange] {
        var gaps = [NSRange]()
        for span in wrappers where span.kind != kind {
            if span.start < range.location, span.end <= range.end, let end = closes[span.end] {
                gaps.append(NSRange(location: end, length: span.end - end))
            }
            if span.start >= range.location, span.end > range.end, let start = opens[span.start] {
                gaps.append(NSRange(location: span.start, length: start - span.start))
            }
        }
        gaps.sort { $0.location < $1.location }
        var slices = [NSRange]()
        func append(_ start: Int, _ end: Int) {
            var a = start
            var b = end
            while a < b && (text.character(at: a) == 32 || text.character(at: a) == 9) { a += 1 }
            while a < b && (text.character(at: b - 1) == 32 || text.character(at: b - 1) == 9) { b -= 1 }
            if b > a { slices.append(NSRange(location: a, length: b - a)) }
        }
        var gap = 0
        for line in lines {
            var start = max(line.location, range.location)
            let end = min(line.end, range.end)
            while gap < gaps.count && gaps[gap].location < end {
                append(start, gaps[gap].location)
                start = max(start, gaps[gap].end)
                gap += 1
            }
            append(start, end)
        }
        return slices
    }
}

/// TextKit implementations supply source coordinates and one undoable edit.
/// Markdown transformations stay identical across input devices.
package protocol MarkdownEditing: AnyObject {
    var source: String { get }
    var markdown: Bool { get }
    var sourceSelection: NSRange { get }
    var wrappingSelection: NSRange { get }
    var commandModel: Markdown { get }
    func replace(_ range: NSRange, with replacement: String, select: NSRange?, reveal: Bool)
}

extension MarkdownEditing {
    private func edit(_ range: NSRange, with replacement: String, select: NSRange? = nil) {
        replace(range, with: replacement, select: select, reveal: true)
    }

    /// Pasting into an empty item replaces the placeholder marker. Leave
    /// ordinary text, selected text and literal code to the native paste path.
    package func pasteListItem(_ text: String, replacing cursor: NSRange) -> Bool {
        guard markdown, cursor.length == 0, cursor.location <= source.units else { return false }
        let incoming = text.ns
        var firstEnd = 0
        incoming.getLineStart(nil, end: nil, contentsEnd: &firstEnd, for: .init(location: 0, length: 0))
        guard firstEnd > 0,
            let first = listMarker.firstMatch(
                in: text, range: NSRange(location: 0, length: firstEnd))
        else { return false }
        var start = 0
        var end = 0
        var bodyEnd = 0
        source.ns.getLineStart(&start, end: &end, contentsEnd: &bodyEnd, for: cursor)
        let line = NSRange(location: start, length: bodyEnd - start)
        let placeholder = source.slice(line)
        guard let marker = listMarker.firstMatch(in: placeholder, range: .init(location: 0, length: line.length)),
            marker.range.length == line.length, cursor.location > start + marker.range(at: 1).length,
            !commandModel.spans.contains(where: { $0.kind == "codeblock" && $0.range.includes(start) })
        else { return false }
        let indent = placeholder.slice(marker.range(at: 1))
        let prefix = text.slice(first.range(at: 1))
        var lines = text.components(separatedBy: "\n")
        if end > bodyEnd && lines.last == "" { lines.removeLast() }
        for index in lines.indices where !lines[index].isEmpty {
            if lines[index].hasPrefix(prefix) { lines[index].removeFirst(prefix.count) }
            lines[index] = indent + lines[index]
        }
        edit(line, with: lines.joined(separator: "\n"))
        return true
    }

    package func continueLine() -> Bool {
        let cursor = sourceSelection
        if cursor.length != 0 { return false }
        let line = source.line(at: cursor.location)
        let before = source.slice(NSRange(location: line.location, length: cursor.location - line.location))
        let indent = String(before.prefix { $0 == " " || $0 == "\t" })
        if markdown {
            let pattern = #"^([ \t]*)([-+*] (?:\[[xX ]\] )?|[0-9]+\. |> )(.*)$"#
            if let match = try? NSRegularExpression(pattern: pattern).firstMatch(
                in: before, range: NSRange(location: 0, length: before.units))
            {
                var marker = before.slice(match.range(at: 2))
                if before.slice(match.range(at: 3)).isEmpty {
                    edit(NSRange(location: line.location, length: before.units), with: indent)
                    return true
                }
                if marker.contains("[") {
                    marker = String(marker.prefix(2)) + "[ ] "
                } else if let n = Int(marker.dropLast(2)), n < Int.max {
                    marker = "\(n+1). "
                }
                edit(cursor, with: "\n" + indent + marker)
                return true
            }
        }
        if !indent.isEmpty {
            edit(cursor, with: "\n" + indent)
            return true
        }
        return false
    }

    // Keep the original text selected, so two separate '*' keystrokes
    // produce **bold** and a second '=' completes a highlight.
    package func surroundSelection(with token: String) -> Bool {
        guard markdown, token.utf8.count <= 3 else { return false }
        let closing: String
        switch token {
        case "*", "**", "***", "_", "__", "___", "~", "~~", "^", "=", "==", "`", "``", "```":
            closing = token
        case "[": closing = "]"
        case "[[": closing = "]]"
        default: return false
        }
        let range = wrappingSelection
        guard range.length > 0 else { return false }
        if formatList(range, kind: inlineKinds[token] ?? "", left: token, right: closing, typing: true) { return true }
        edit(
            range, with: token + source.slice(range) + closing,
            select: NSRange(location: range.location + token.units, length: range.length))
        return true
    }

    package func indentList(outdent: Bool) -> Bool {
        let selection = sourceSelection
        let range = source.ns.lineRange(for: selection)
        var lines = source.slice(range).components(separatedBy: "\n")
        let pattern = #"^[ \t]*(?:[-+*]|\d+[.)])(?:[ \t]+|$)"#
        guard let first = lines.first, first.range(of: pattern, options: .regularExpression) != nil else {
            return false
        }
        let prefix = first.prefix { $0 == " " || $0 == "\t" }
        if outdent && prefix.isEmpty { return true }
        var step = "\t"
        if prefix.last == " " {
            // Follow the indentation of the closest shallower list item.
            var width = min(prefix.count, 2)
            var position = range.location
            for _ in 0..<128 where position > 0 {
                let previous = source.line(at: position - 1)
                let line = source.slice(previous)
                position = previous.location
                let count = line.prefix { $0 == " " || $0 == "\t" }.count
                if count < prefix.count && line.range(of: pattern, options: .regularExpression) != nil {
                    width = min(4, prefix.count - count)
                    break
                }
            }
            step = String(repeating: " ", count: width)
        }
        var start = selection.location
        var end = selection.end
        var offset = range.location
        for i in lines.indices {
            let line = lines[i]
            defer { offset += line.units + 1 }
            guard !line.isEmpty else { continue }
            let removed = outdent ? line.prefix(step.units).prefix { $0 == " " || $0 == "\t" }.count : 0
            let insert = outdent ? "" : step
            lines[i] = insert + line.dropFirst(removed)
            if offset <= selection.location { start += insert.units - min(removed, selection.location - offset) }
            if offset <= selection.end { end += insert.units - min(removed, selection.end - offset) }
        }
        edit(
            range, with: lines.joined(separator: "\n"), select: NSRange(location: start, length: max(0, end - start)))
        return true
    }

    package func highlight(_ color: String? = "yellow") {
        let prefix = color.map { $0 == "yellow" ? "==" : "==\($0):" } ?? ""
        decorate("highlight", prefix: prefix, suffix: "==")
    }

    package func textColor(_ hex: String?) {
        guard hex == nil || hex?.range(of: #"^#[0-9a-fA-F]{6}$"#, options: .regularExpression) != nil else { return }
        decorate("textColor", prefix: hex.map { "<span style=\"color:\($0)\">" } ?? "", suffix: "</span>")
    }

    package func fontFace(_ face: String?) {
        if let face,
            face.isEmpty || face.utf8.count > 256
                || face.rangeOfCharacter(from: CharacterSet(charactersIn: "\";<>\\\r\n{}")) != nil
        {
            return
        }
        decorate("font", prefix: face.map { "<span style=\"font-family:\($0)\">" } ?? "", suffix: "</span>")
    }

    private func decorate(_ kind: String, prefix: String, suffix: String) {
        let selection = sourceSelection
        if formatList(selection, kind: kind, left: prefix, right: suffix) { return }
        let current = commandModel
        if let mark = current.spans.filter({
            $0.kind == kind && $0.start <= selection.location && $0.end >= selection.end
        }).min(by: { $0.range.length < $1.range.length }),
            let opening = current.spans.first(where: { $0.kind == "hide" && $0.start == mark.start }),
            let closing = current.spans.first(where: { $0.kind == "hide" && $0.end == mark.end }),
            opening.end <= closing.start
        {
            let content = source.slice(NSRange(location: opening.end, length: closing.start - opening.end))
            let value = prefix.isEmpty ? content : prefix + content + suffix
            let remove = value == source.slice(mark.range)
            edit(
                mark.range, with: remove ? content : value,
                select: NSRange(location: mark.start + (remove ? 0 : prefix.units), length: content.units))
        } else if !prefix.isEmpty {
            wrap(prefix, suffix)
        }
    }

    package func wrap(_ left: String, _ right: String? = nil, placeholder: String = "text") {
        let r = sourceSelection
        let end = right ?? left
        if let kind = inlineKinds[left], formatList(r, kind: kind, left: left, right: end) { return }
        let value = r.length > 0 ? source.slice(r) : placeholder
        let start = r.location - left.units
        if start >= 0 && r.end + end.units <= source.units
            && source.slice(NSRange(location: start, length: left.units)) == left
            && source.slice(NSRange(location: r.end, length: end.units)) == end
        {
            edit(
                NSRange(location: start, length: r.length + left.units + end.units), with: value,
                select: NSRange(location: start, length: value.units))
        } else {
            edit(
                r, with: left + value + end, select: NSRange(location: r.location + left.units, length: value.units))
        }
    }

    /// Formatting cannot cross a Markdown list boundary. Transform the selected
    /// part of each item, then publish the whole change as one undoable edit.
    private func formatList(
        _ selection: NSRange, kind: String, left: String, right: String, typing: Bool = false
    ) -> Bool {
        guard markdown, selection.length > 0 else { return false }
        let text = source.ns
        var offset = text.lineRange(for: selection).location
        var lines = [NSRange]()
        var containsList = false
        while offset < selection.end {
            var end = 0
            var bodyEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &bodyEnd, for: .init(location: offset, length: 0))
            defer { offset = end }
            let line = text.substring(with: NSRange(location: offset, length: bodyEnd - offset))
            let marker = listMarker.firstMatch(in: line, range: .init(location: 0, length: line.units))
            if marker != nil { containsList = true }
            let content = offset + (marker?.range.length ?? 0)
            lines.append(NSRange(location: content, length: bodyEnd - content))
        }
        guard containsList else { return false }
        let model = commandModel
        // The visible selection may leave only the outermost opening and
        // closing delimiters behind. Include complete inline runs so a new
        // style nests around them on every line instead of crossing them.
        let selectionInfo = SelectionFormatting(selection, in: model, inlineOnly: true)
        let slices = selectionInfo.listSlices(lines, in: text, applying: kind)
        let opens = selectionInfo.opens
        let closes = selectionInfo.closes
        let marks = selectionInfo.wrappers.filter { $0.kind == kind }.sorted { $0.start < $1.start }
        var excluded = model.blocks.filter { $0.kind == "meta" }.map(\.range)
        excluded += model.spans.compactMap { $0.kind == "codeblock" ? $0.range : nil }
        excluded.sort { $0.location < $1.location }
        var index = 0
        var skip = 0
        let specific = ["highlight", "textColor", "font"].contains(kind)
        func visibleText(from start: Int, to end: Int) -> Bool {
            var offset = start
            while offset < end {
                if let next = opens[offset], next > offset, next <= end {
                    offset = next
                } else if text.character(at: offset) == 32 || text.character(at: offset) == 9 {
                    offset += 1
                } else {
                    return true
                }
            }
            return false
        }
        var pieces = [ListPiece]()
        for (line, slice) in slices.enumerated() {
            while skip < excluded.count && excluded[skip].end <= slice.location { skip += 1 }
            if skip < excluded.count && excluded[skip].includes(slice.location) { continue }
            while index < marks.count && marks[index].end <= slice.location { index += 1 }
            // Flatten any already-styled runs inside this slice before
            // wrapping the whole item. Otherwise a partly bold item can
            // acquire four adjacent asterisks and stop parsing as intended.
            var piece = ListPiece(selected: slice, range: slice, body: "", matches: true)
            var cursor = slice.location
            var found = false
            while index < marks.count && marks[index].start < slice.end {
                let mark = marks[index]
                index += 1
                guard let start = opens[mark.start], let end = closes[mark.end], end >= start,
                    start < slice.end, end > cursor, mark.end <= text.length,
                    !typing || (slice.location <= start && slice.end >= end)
                else { continue }
                if cursor < mark.start {
                    if visibleText(from: cursor, to: mark.start) { piece.matches = false }
                    piece.body += text.substring(with: NSRange(location: cursor, length: mark.start - cursor))
                }
                // A single Markdown span can cover continuation lines of an
                // item. Consume each line once, with the real delimiters only
                // at the outer ends. Preserve indentation in the gaps.
                let continuesBefore = line > 0 && mark.start < slices[line - 1].end
                let continuesAfter = line + 1 < slices.count && mark.end > slices[line + 1].location
                let first = continuesBefore ? slice.location : mark.start
                let last = continuesAfter ? slice.end : mark.end
                piece.range = NSUnionRange(piece.range, NSRange(location: first, length: last - first))
                let opening = text.substring(with: NSRange(location: mark.start, length: start - mark.start))
                let closing = text.substring(with: NSRange(location: end, length: mark.end - end))
                if specific && (opening != left || closing != right) { piece.matches = false }
                // The selection can cut into the first and last formatted
                // runs. Reclose the untouched words, leaving spaces outside
                // the delimiters so Markdown can still parse both halves.
                var a = max(start, first)
                var b = min(end, last)
                if a < slice.location && visibleText(from: start, to: slice.location) {
                    a = slice.location
                    let prefix = text.substring(with: NSRange(location: start, length: a - start))
                    let gap = prefix.reversed().prefix(while: \.isWhitespace).count
                    piece.before = opening + prefix.dropLast(gap) + closing + prefix.suffix(gap)
                }
                if b > slice.end && visibleText(from: slice.end, to: end) {
                    b = slice.end
                    let suffix = text.substring(with: NSRange(location: b, length: end - b))
                    let gap = suffix.prefix(while: \.isWhitespace)
                    piece.after = gap + opening + suffix.dropFirst(gap.count) + closing
                }
                piece.body += text.substring(with: NSRange(location: a, length: b - a))
                found = true
                cursor = last
                if continuesAfter {
                    index -= 1
                    break
                }
            }
            if cursor < piece.range.end {
                piece.body += text.substring(with: NSRange(location: cursor, length: piece.range.end - cursor))
                if visibleText(from: cursor, to: piece.range.end) { piece.matches = false }
            }
            if typing { piece.body = text.substring(with: piece.range) }
            piece.matches = piece.matches && found
            pieces.append(piece)
        }
        guard let first = pieces.first, let last = pieces.last else { return true }
        let remove = left.isEmpty || (!typing && pieces.allSatisfy(\.matches))
        var result = ""
        var leading = first.before.units + (remove ? 0 : left.units)
        var trailing = last.after.units + (remove ? 0 : right.units)
        var cursor = first.range.location
        for piece in pieces {
            guard piece.range.location >= cursor else { return true }
            result += text.substring(with: .init(location: cursor, length: piece.range.location - cursor))
            if !remove && !typing && piece.matches && (!piece.before.isEmpty || !piece.after.isEmpty) {
                // A partly selected word may already be styled. Preserve its
                // original run rather than creating adjacent delimiters.
                result += text.substring(with: piece.range)
                if piece.range == first.range { leading = piece.selected.location - piece.range.location }
                if piece.range == last.range { trailing = piece.range.end - piece.selected.end }
            } else {
                result += piece.before
                result += remove ? piece.body : left + piece.body + right
                result += piece.after
            }
            cursor = piece.range.end
        }
        let range = NSRange(location: first.range.location, length: last.range.end - first.range.location)
        let start = range.location + leading
        let count = result.units - leading - trailing
        if result != text.substring(with: range) {
            edit(range, with: result, select: NSRange(location: start, length: count))
        }
        return true
    }

    package func prefix(_ marker: String) {
        let r = source.ns.lineRange(for: sourceSelection)
        let next = Markdown.applyingPrefix(marker, to: source.slice(r))
        edit(
            r, with: next,
            select: NSRange(location: r.location + next.units - (next.hasSuffix("\n") ? 1 : 0), length: 0))
    }
}
