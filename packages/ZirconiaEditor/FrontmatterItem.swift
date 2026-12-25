import Foundation
import ZirconiaCore
import ZirconiaShared

/// A display-only view of the top-level fields the Markdown parser found.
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

    private static func unquote(_ value: String) -> String {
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
