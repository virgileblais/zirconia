import Foundation

struct TextQuery: Equatable {
    enum Mode: String, CaseIterable {
        case text, regex, glob
        var hint: String {
            switch self {
            case .text: return "Find in file"
            case .regex: return "Regex, e.g. (item)-(\\d+)"
            case .glob: return "Glob, e.g. item-??"
            }
        }
    }
    var pattern: String
    var mode: Mode = .text
    var caseSensitive = false
    var wholeWord = false

    var options: [String: Any] {
        ["pattern": pattern, "mode": mode.rawValue, "caseSensitive": caseSensitive, "wholeWord": wholeWord]
    }
    func match(
        in text: String, cursor: Int = 0, index: Int? = nil,
        replacing value: String? = nil, all: Bool = false
    ) throws -> TextMatch {
        var request = options
        request["cursor"] = max(0, cursor)
        request["index"] = index
        request["replacement"] = value
        request["all"] = all
        return try core("find", text, encodeJSON(request))
    }
}

struct TextMatch: Decodable {
    let count, index, start, end: Int
    let replacement: String?
    var range: NSRange { NSRange(location: start, length: end - start) }
    func applying(to text: String) -> String {
        guard count > 0, let replacement else { return text }
        return text.replacing(range, with: replacement)
    }
}
