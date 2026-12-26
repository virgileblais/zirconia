import Foundation
import ZirconiaCore
import ZirconiaShared

/// A display view of the top-level fields the Markdown parser found.
/// Keep the source slices for nested values that the search catalog flattens.
package struct FrontmatterItem {
    package let key: String
    package let value: String
    package let isTag: Bool

    package init(_ field: Property, header: NSString) {
        key = Self.unquote(field.key)
        isTag = ["tag", "tags"].contains(key.lowercased())
        if !field.complex {
            let raw = field.value
            if raw.hasPrefix("[") && raw.hasSuffix("]") {
                let list = Self.items(in: raw.dropFirst().dropLast())
                value = list.map { [isTag] in Self.join($0, tags: isTag) } ?? raw
            } else if isTag, raw.contains(","), let list = Self.items(in: raw[...]) {
                value = Self.join(list, tags: true)
            } else {
                value = Self.join([raw], tags: isTag)
            }
            return
        }
        let original = header.substring(with: field.range)
        let lines = String(original.drop(while: { $0 != ":" }).dropFirst()).components(separatedBy: "\n")
        let first = lines[0].trimmed
        let rest = lines.dropFirst().map { $0.trimmingCharacters(in: .newlines) }
        let nonempty = rest.filter { !$0.trimmed.isEmpty }
        if first.isEmpty && !nonempty.isEmpty && nonempty.allSatisfy({ $0.trimmed.hasPrefix("- ") }) {
            value = Self.join(nonempty.map { String($0.trimmed.dropFirst(2)) }, tags: isTag)
            return
        }
        let indent = nonempty.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        let body = rest.map { String($0.dropFirst(indent)) }
        switch first {
        case "|", "|-", "|+", "": value = body.joined(separator: "\n")
        case ">", ">-", ">+": value = body.joined(separator: " ")
        default: value = ([first] + body).joined(separator: "\n")
        }
    }

    fileprivate static func unquote(_ value: String) -> String {
        if value.hasPrefix("\""), let text = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) {
            return text
        }
        if value.count >= 2, value.first == "'", value.last == "'" {
            return value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
        }
        return value
    }

    // A comma inside a quoted label belongs to that label. Leave more complex
    // flow collections intact so that nested data is never split into tags.
    private static func items(in text: Substring) -> [String]? {
        var items = [String]()
        var token = ""
        var quote: Character?
        var remaining = text
        while let ch = remaining.popFirst() {
            if let current = quote {
                let escaped = current == "\"" && ch == "\\"
                let doubled = current == "'" && ch == "'" && remaining.first == "'"
                if escaped || doubled, let next = remaining.popFirst() {
                    token.append(ch)
                    token.append(next)
                    continue
                }
                if ch == current { quote = nil }
            } else if ch == "," {
                items.append(token.trimmed)
                token = ""
                continue
            } else if token.isEmpty && ch.isWhitespace {
                continue
            } else if token.isEmpty && (ch == "\"" || ch == "'") {
                quote = ch
            } else if "[{".contains(ch) {
                return nil
            }
            token.append(ch)
        }
        guard quote == nil else { return nil }
        if !token.trimmed.isEmpty { items.append(token.trimmed) }
        return items
    }

    private static func join(_ items: [String], tags: Bool) -> String {
        items.map { item in
            let value = unquote(item)
            return tags && !value.isEmpty && !value.hasPrefix("#") ? "#" + value : value
        }.joined(separator: tags ? "  " : " · ")
    }
}

/// Edit one source slice. A rendered list has already lost its delimiters
/// and quoting, so never use the display string to reconstruct YAML.
package struct FrontmatterEdit {
    package let text: String
    private let header: String
    private let range: NSRange
    private let isKey: Bool
    private let quote: Character?

    package init(header: String, field: Property, key: Bool) {
        self.header = header
        isKey = key
        let raw = header.slice(field.range)
        let colon = raw.ns.range(of: ":").location
        if key {
            range = NSRange(location: field.start, length: field.key.units)
        } else {
            var value = raw.ns.substring(from: colon + 1)
            let gap = value.prefix { $0 == " " || $0 == "\t" }.count
            value = String(value.dropFirst(gap))
            if !field.complex { value = Self.beforeComment(value) }
            range = NSRange(location: field.start + colon + 1 + gap, length: value.units)
        }
        let original = header.slice(range)
        let plain = FrontmatterItem.unquote(original)
        quote = plain != original ? original.first : nil
        text = plain
    }

    private static func beforeComment(_ value: String) -> String {
        var quote: Character?
        var escaped = false
        var afterSpace = true
        for index in value.indices {
            let character = value[index]
            if escaped {
                escaped = false
            } else if let current = quote {
                if current == character { quote = nil }
                if current == "\"" && character == "\\" { escaped = true }
            } else if character == "#", afterSpace {
                return String(value[..<index]).trimmed
            } else if (character == "'" || character == "\"") && (afterSpace || value.hasPrefix("[")) {
                quote = character
            }
            afterSpace = character.isWhitespace
        }
        return value.trimmed
    }

    package func patch(_ input: String) throws -> TextPatch? {
        guard !input.utf8.elementsEqual(text.utf8) else { return nil }
        let invalid = AppError("Keep each property on its own line and indent any continuation lines.")
        guard !input.utf8.contains(0) else { throw invalid }
        if isKey && (input.trimmed.isEmpty || input.contains(":") || input.contains(where: \.isNewline)) {
            throw AppError("Choose a nonempty property name without a colon or line break.")
        }
        var value = isKey ? input.trimmed : input
        switch quote {
        case "'": value = "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
        case "\"": value = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        default:
            let lines = value.components(separatedBy: .newlines)
            guard
                lines.dropFirst().allSatisfy({
                    $0.isEmpty || $0.hasPrefix(" ") || $0.hasPrefix("\t") || $0.hasPrefix("- ")
                })
            else { throw invalid }
            if header.contains("\r\n") {
                value = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
            }
        }
        if !isKey && !value.isEmpty {
            if header.ns.character(at: range.location - 1) == 58 && value.first?.isNewline != true {
                value = " " + value
            }
            if range.end < header.units && header.ns.character(at: range.end) == 35 { value += " " }
        }
        let next = header.replacing(range, with: value)
        let original = try Markdown.parse(header)
        let parsed = try Markdown.parse(next)
        guard parsed.blocks.first?.kind == "meta", parsed.blocks.first?.end == next.units,
            parsed.fields.count == original.fields.count
        else { throw invalid }
        if isKey && Set(parsed.fields.map(\.key)).count < Set(original.fields.map(\.key)).count {
            throw AppError("That property name is already in use.")
        }
        return TextPatch(range, value)
    }
}
