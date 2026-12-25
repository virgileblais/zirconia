import Foundation
import ZirconiaCore
import ZirconiaShared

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
            if value == source.slice(mark.range) { return }
            edit(
                mark.range, with: value, select: NSRange(location: mark.start + prefix.units, length: content.units))
        } else if !prefix.isEmpty {
            wrap(prefix, suffix)
        }
    }

    package func wrap(_ left: String, _ right: String? = nil, placeholder: String = "text") {
        let r = sourceSelection
        let end = right ?? left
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
    package func prefix(_ marker: String) {
        let r = source.ns.lineRange(for: sourceSelection)
        let next = Markdown.applyingPrefix(marker, to: source.slice(r))
        edit(
            r, with: next,
            select: NSRange(location: r.location + next.units - (next.hasSuffix("\n") ? 1 : 0), length: 0))
    }
}
