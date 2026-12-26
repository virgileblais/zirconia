import Foundation
import ZirconiaCore
import ZirconiaShared

extension Markdown {
    private static let linePrefix = try! NSRegularExpression(
        pattern:
            #"^([ \t]*)(#{1,6}(?:[ \t]+|$)|[-*+](?:[ \t]+|$)(?:\[[xX ]\](?:[ \t]+|$))?|\d+[.)](?:[ \t]+|$)|>[ \t]*)?"#)

    /// Match the complete marker, so choosing Bullets on a checkbox
    /// converts its type instead of toggling the shared dash off.
    package static func applyingPrefix(_ marker: String, to source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        let count = lines.count - (source.hasSuffix("\n") ? 1 : 0)
        let parts = lines.prefix(count).map { line -> (indent: String, kind: String, content: String, checked: Bool) in
            let match = linePrefix.firstMatch(in: line, range: NSRange(location: 0, length: line.units))!
            let indent = line.slice(match.range(at: 1))
            let content = line.ns.substring(from: match.range.end)
            guard match.range(at: 2).location != NSNotFound else { return (indent, "", content, false) }
            let previous = line.slice(match.range(at: 2)).trimmed
            if previous.contains("[") { return (indent, "- [ ] ", content, previous.lowercased().contains("[x]")) }
            if previous.first?.isNumber == true { return (indent, "1. ", content, false) }
            if ["+", "*", "-"].contains(previous) { return (indent, "- ", content, false) }
            return (indent, previous + " ", content, false)
        }
        let remove = marker.isEmpty || parts.allSatisfy { $0.kind == marker }
        for (i, part) in parts.enumerated() {
            let prefix: String
            if remove {
                prefix = ""
            } else if marker == "1. " {
                prefix = "\(i+1). "
            } else if marker == "- [ ] " && part.checked {
                prefix = "- [x] "
            } else {
                prefix = marker
            }
            lines[i] = part.indent + prefix + part.content
        }
        return lines.joined(separator: "\n")
    }

    // Copy an entire Markdown construct with its delimiters when all of its
    // content is selected. Process inner spans first so **_words_** keeps
    // both wrappers. A partial word or a selection of just a marker is exact.
    package func includingFormatting(_ selection: NSRange) -> NSRange {
        guard selection.length > 0 else { return selection }
        return SelectionFormatting(selection, in: self, inlineOnly: false).range
    }
}

struct SelectionFormatting {
    let range: NSRange
    private(set) var opens = [Int: Int]()
    private(set) var closes = [Int: Int]()
    private(set) var wrappers = [Span]()

    init(_ selection: NSRange, in model: Markdown, inlineOnly: Bool) {
        for span in model.spans {
            if span.kind == "hide" {
                opens[span.start] = max(opens[span.start] ?? span.start, span.end)
                closes[span.end] = min(closes[span.end] ?? span.end, span.start)
            } else if span.end > selection.location && span.start < selection.end {
                switch span.kind {
                case "heading", "codeblock", "quote":
                    if !inlineOnly { wrappers.append(span) }
                case "bold", "italic", "underline", "strike", "sub", "sup", "highlight", "font", "textColor",
                    "code", "link":
                    wrappers.append(span)
                default: break
                }
            }
        }
        var result = selection
        wrappers.sort { $0.range.length < $1.range.length }
        for wrapper in wrappers {
            let start = opens[wrapper.start] ?? wrapper.start
            let end = closes[wrapper.end] ?? wrapper.end
            if start < end && result.location <= start && end <= result.end {
                result = NSUnionRange(result, wrapper.range)
            }
        }
        range = result
    }
}

// Display substitutions never enter the file or its undo history. Both sets
// of positions are in TextKit's UTF-16 coordinates.
package struct Projection {
    package struct Change {
        package var raw: NSRange
        package var visible: NSRange
        package var kind: String
        package var block: Block?
        package var text: String
        package init(_ raw: NSRange, _ text: String, _ kind: String, block: Block? = nil) {
            self.raw = raw
            self.visible = NSRange(location: 0, length: text.units)
            self.kind = kind
            self.block = block
            self.text = text
        }
    }
    package private(set) var changes = [Change]()
    package private(set) var display: String

    package init(source: String, model: Markdown, live: Bool, active: NSRange?, folded: Set<Int>) {
        if !live && folded.isEmpty {
            display = source
            return
        }
        var edits = [Change]()
        for heading in model.headings where folded.contains(heading.start) && heading.end > heading.body {
            let range = NSRange(location: heading.body, length: heading.end - heading.body)
            edits.append(Change(range, "▸  Show section\n", "fold"))
        }
        if live {
            func inactive(_ range: NSRange) -> Bool {
                guard let active else { return true }
                return NSIntersectionRange(active, range).length == 0 && !range.includes(active.location)
            }
            for b in model.blocks where inactive(b.range) {
                edits.append(Change(b.range, b.kind == "meta" ? "" : "\u{fffc}", b.kind, block: b))
            }
            for span in model.spans where span.kind == "mathMarker" || inactive(span.range) {
                let replacement: String
                switch span.kind {
                case "hide", "blockID", "mathMarker": replacement = ""
                case "bullet": replacement = "•"
                case "task", "rule": replacement = "\u{fffc}"
                default: continue
                }
                edits.append(Change(span.range, replacement, span.kind))
            }
        }
        edits.sort { a, b in
            if a.raw.location != b.raw.location { return a.raw.location < b.raw.location }
            if a.raw.length != b.raw.length { return a.raw.length > b.raw.length }
            return a.kind == "fold" && b.kind != "fold"
        }
        let original = source.ns
        let buffer = NSMutableString(capacity: original.length)
        var cursor = 0
        for var edit in edits where edit.raw.location >= cursor && edit.raw.end <= original.length {
            let gap = NSRange(location: cursor, length: edit.raw.location - cursor)
            if gap.length > 0 { buffer.append(original.substring(with: gap)) }
            edit.visible.location = buffer.length
            buffer.append(edit.text)
            changes.append(edit)
            cursor = edit.raw.end
        }
        buffer.append(original.substring(from: cursor))
        display = buffer as String
    }

    private func boundary(_ before: (Change) -> Bool) -> Int {
        var lo = 0
        var hi = changes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if before(changes[mid]) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    package func visibleOffset(_ raw: Int) -> Int {
        let i = boundary { $0.raw.location <= raw }
        if i == 0 { return raw }
        let c = changes[i - 1]
        if raw < c.raw.end { return c.visible.location }
        return c.visible.end + raw - c.raw.end
    }
    package func rawOffset(_ shown: Int, downstream: Bool = true) -> Int {
        let i = boundary { downstream ? $0.visible.end <= shown : $0.visible.location < shown }
        if i < changes.count && changes[i].visible.includes(shown) { return changes[i].raw.location }
        if i == 0 { return shown }
        let c = changes[i - 1]
        if shown < c.visible.end { return c.raw.end }
        return c.raw.end + shown - c.visible.end
    }
    package func rawRange(_ shown: NSRange) -> NSRange {
        let start = rawOffset(shown.location)
        let end = shown.length > 0 ? rawOffset(shown.end, downstream: false) : start
        return NSRange(location: start, length: max(0, end - start))
    }
    // A whole-document edit must include front matter and both ends of any
    // formatting. A normal selection keeps the surrounding Markdown intact.
    package func editingRange(_ shown: NSRange) -> NSRange {
        if shown.location == 0 && shown.length > 0 && shown.length == display.units {
            return NSRange(location: 0, length: rawOffset(shown.end))
        }
        var raw = rawRange(shown)
        if raw.length > 0 {
            // Replacing/deleting the last digit also removes the hidden
            // calculation marker. Typing a replacement makes it plain text.
            let i = boundary { $0.raw.location < raw.end }
            if i < changes.count, changes[i].raw.location == raw.end, changes[i].kind == "mathMarker" {
                raw.length += changes[i].raw.length
            }
        }
        return raw
    }
    package func visibleRange(_ raw: NSRange) -> NSRange {
        let start = visibleOffset(raw.location)
        return NSRange(location: start, length: max(0, visibleOffset(raw.end) - start))
    }
    package func at(_ shown: Int) -> Change? {
        let i = boundary { $0.visible.end <= shown }
        return i < changes.count && changes[i].visible.includes(shown) ? changes[i] : nil
    }

    /// The text layout asks about just the visible portion on every scroll.
    package func substitutions(in region: NSRange) -> ArraySlice<Change> {
        let start = boundary { $0.visible.end <= region.location }
        let end = boundary { $0.visible.location < region.end }
        return changes[start..<max(start, end)]
    }

    // Keep offsets coherent during a burst of keystrokes while a fresh parse
    // is pending, without reparsing or rebuilding attachments on each key.
    package mutating func apply(raw: NSRange, shown: NSRange, text: String) {
        display = display.replacing(shown, with: text)
        guard !changes.isEmpty else { return }
        let from = boundary { $0.raw.end <= raw.location }
        let to = boundary { $0.raw.location < raw.end }
        if from < to { changes.removeSubrange(from..<to) }
        let rawDelta = text.units - raw.length
        let visibleDelta = text.units - shown.length
        if rawDelta != 0 || visibleDelta != 0 {
            for i in from..<changes.count {
                changes[i].raw.location += rawDelta
                changes[i].visible.location += visibleDelta
                changes[i].block?.start += rawDelta
                changes[i].block?.end += rawDelta
            }
        }
    }
}

package enum NoteAnchor {
    case line(Int)
    case block(String)
    case namedBlock(String, Int)
    case text(String)
    case heading(String)
    case grid(table: Int, row: Int?, col: Int?)

    package init(_ fragment: String) {
        let lower = fragment.lowercased()
        if lower.hasPrefix("heading=") {
            self = .heading(String(fragment.dropFirst(8)))
            return
        }
        if lower.hasPrefix("l"), let n = Int(lower.dropFirst()) {
            self = .line(n)
            return
        }
        if fragment.hasPrefix("^") {
            self = .block(fragment)
            return
        }
        if lower.hasPrefix("block=") {
            let parts = lower.dropFirst(6).components(separatedBy: "&occurrence=")
            self = .namedBlock(parts[0], parts.count == 2 ? max(1, Int(parts[1]) ?? 1) : 1)
            return
        }
        if lower.hasPrefix("text=") {
            self = .text(String(fragment.dropFirst(5)))
            return
        }
        var table = 1
        var row: Int?
        var col: Int?
        for item in lower.split(separator: "&") {
            let parts = item.split(separator: "=", maxSplits: 1)
            let key = parts.count == 2 ? String(parts[0]) : "cell"
            let value = String(parts.last ?? "")
            switch key {
            case "table": table = Int(value) ?? 1
            case "row": row = Int(value)
            case "col", "column": col = Self.colNumber(value)
            case "cell":
                let letters = String(value.prefix(while: { $0.isLetter }))
                if let c = Self.colNumber(letters), let n = Int(value.dropFirst(letters.count)) {
                    row = n
                    col = c
                }
            default: break
            }
        }
        if row != nil || col != nil || lower.hasPrefix("table=") {
            self = .grid(table: max(1, table), row: row.map { max(1, $0) - 1 }, col: col)
        } else {
            self = .heading(fragment)
        }
    }
    package static func colNumber(_ name: String) -> Int? {
        guard !name.isEmpty && name.utf8.count < 7 else { return nil }
        var n = 0
        for c in name.uppercased().utf8 {
            guard (65...90).contains(c) else { return nil }
            n = n * 26 + Int(c - 64)
        }
        return n - 1
    }
    package static func column(_ i: Int) -> String {
        var value = i + 1
        var label = ""
        while value > 0 {
            value -= 1
            label = String(UnicodeScalar(65 + value % 26)!) + label
            value /= 26
        }
        return label
    }
    // Pick words from what the reader sees. Formatting attributes, link
    // destinations and calculation markers must never leak into the label.
    private struct BlockLabels {
        let projection: Projection
        let rendered: NSString
        init(_ source: String, _ model: Markdown) {
            projection = Projection(source: source, model: model, live: true, active: nil, folded: [])
            rendered = projection.display.ns
        }
        func label(_ line: NSRange) -> String {
            let value = rendered.substring(with: projection.visibleRange(line))
            return value.prefix(160).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(8)
                .joined(separator: " ")
        }
        func slug(_ line: NSRange) -> String {
            label(line).lowercased().replacingOccurrences(of: " ", with: "-")
        }
    }

    package static func link(
        path: String, source: String, selection: NSRange, model: Markdown, positions: LineIndex
    ) -> String {
        let selected = source.slice(selection).trimmed
        let anchor: String
        if !selected.isEmpty {
            let text = selected.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? selected
            anchor = "#text=\(text)"
        } else if let h = model.headings.last(where: { $0.start <= selection.location && $0.end >= selection.location })
        {
            if case .heading(let title) = NoteAnchor(h.title), title == h.title {
                anchor = "#" + h.title.wikiComponent
            } else {
                anchor = "#heading=" + h.title.wikiComponent
            }
        } else {
            let line = positions.position(selection.location).line
            anchor = "#L\(line)"
        }
        return "[[/\(path.wikiComponent)\(anchor)]]"
    }

    // A block link should be copyable without modifying its source file.
    // Preserve explicit IDs when present, otherwise use a readable anchor.
    package static func blockLink(path: String, source: String, at offset: Int, model: Markdown) -> String {
        let line = source.line(at: offset)
        let explicit = model.spans.first { $0.kind == "blockID" && line.includes($0.start) }
        let labels = BlockLabels(source, model)
        let label = labels.label(line)
        let slug = labels.slug(line)
        var fragment: String
        if let explicit {
            fragment = explicit.arg
        } else if slug.isEmpty {
            fragment = "L\(LineIndex(source).position(offset).line)"
        } else {
            var occurrence = 1
            let text = source.ns
            var start = 0
            while start < line.location {
                let part = text.lineRange(for: NSRange(location: start, length: 0))
                if labels.slug(part) == slug { occurrence += 1 }
                start = part.end
            }
            fragment = "block=" + slug + (occurrence > 1 ? "&occurrence=\(occurrence)" : "")
        }
        return "[[/\(path.wikiComponent)#\(fragment)|\(label.isEmpty ? "Block" : label)]]"
    }

    package func locate(in source: String, model: Markdown) -> NSRange? {
        switch self {
        case .line(let n):
            var offset = 0
            for _ in 1..<max(1, n) {
                let next = source.line(at: offset).end
                guard next > offset else { return nil }
                offset = next
            }
            return source.line(at: offset)
        case .block(let key):
            if let span = model.spans.first(where: { $0.kind == "blockID" && $0.arg == key }) {
                return source.line(at: span.start)
            }
        case .namedBlock(let slug, let occurrence):
            guard !slug.isEmpty else { return nil }
            let text = source.ns
            let labels = BlockLabels(source, model)
            var start = 0
            var remaining = occurrence
            while start < text.length {
                let line = text.lineRange(for: NSRange(location: start, length: 0))
                if labels.slug(line) == slug {
                    remaining -= 1
                    if remaining == 0 { return line }
                }
                start = line.end
            }
        case .text(let text):
            let match = source.ns.range(of: text, options: [.caseInsensitive])
            if match.location != NSNotFound { return match }
        case .heading(let name):
            let norm: (String) -> String = {
                $0.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
            }
            if let h = model.headings.first(where: { norm($0.title) == norm(name) }) {
                return source.line(at: h.start)
            }
        case .grid(let table, _, _):
            return model.blocks.lazy.filter { $0.kind == "table" }.dropFirst(table - 1).first?.range
        }
        return nil
    }
}

// A sorted index avoids a walk from the beginning of the document every time
// TextKit reports a caret move. Edits only splice the affected line starts.
package struct LineIndex {
    private var starts: [Int]
    package init(_ text: String = "") {
        starts = [0]
        starts.append(contentsOf: Self.newlines(text, offset: 0))
    }
    private static func newlines(_ value: String, offset: Int) -> [Int] {
        var result = [Int]()
        for (i, unit) in value.utf16.enumerated() where unit == 10 { result.append(offset + i + 1) }
        return result
    }
    private func index(_ offset: Int) -> Int {
        var a = 0
        var b = starts.count
        while a < b {
            let i = (a + b) / 2
            if starts[i] <= offset { a = i + 1 } else { b = i }
        }
        return max(0, a - 1)
    }
    package func position(_ offset: Int) -> (line: Int, column: Int) {
        let i = index(offset)
        return (i + 1, offset - starts[i] + 1)
    }
    package mutating func replace(_ range: NSRange, with text: String) {
        let a = index(range.location) + 1
        let b = index(range.end) + 1
        let inserted = Self.newlines(text, offset: range.location)
        let delta = text.units - range.length
        if delta != 0 {
            for i in b..<starts.count { starts[i] += delta }
        }
        starts.replaceSubrange(a..<b, with: inserted)
    }
}
