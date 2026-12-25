import Foundation
import ZirconiaShared

package struct TextQuery: Equatable {
    package init(pattern: String, mode: Mode = .text, caseSensitive: Bool = false, wholeWord: Bool = false) {
        self.pattern = pattern
        self.mode = mode
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
    }

    package enum Mode: String, CaseIterable {
        case text, regex, glob
        package var hint: String {
            switch self {
            case .text: return "Find in file"
            case .regex: return "Regex, e.g. (item)-(\\d+)"
            case .glob: return "Glob, e.g. item-??"
            }
        }
    }
    package var pattern: String
    package var mode: Mode = .text
    package var caseSensitive = false
    package var wholeWord = false

    package var options: [String: Any] {
        ["pattern": pattern, "mode": mode.rawValue, "caseSensitive": caseSensitive, "wholeWord": wholeWord]
    }
    package func match(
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

package struct TextMatch: Decodable {
    package let count, index, start, end: Int
    package let replacement: String?
    package var range: NSRange { NSRange(location: start, length: end - start) }
    package func applying(to text: String) -> String {
        guard count > 0, let replacement else { return text }
        return text.replacing(range, with: replacement)
    }
}
