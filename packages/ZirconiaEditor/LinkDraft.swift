import Foundation
import ZirconiaCore
import ZirconiaShared

/// A completion replaces the unfinished target, preserving an existing label,
/// heading fragment, embed marker and closing brackets.
package struct LinkDraft {
    package let query: String
    package let range: NSRange
    private let suffix: String
    private let embed: Bool

    package init?(_ source: String, caret: Int) {
        guard caret >= 2, caret <= source.units else { return nil }
        let text = source.ns
        let start = max(0, caret - 1024)
        let opener = text.range(of: "[[", options: .backwards, range: NSRange(location: start, length: caret - start))
        guard opener.location != NSNotFound, opener.location == 0 || text.character(at: opener.location - 1) != 92
        else { return nil }
        let typed = source.slice(NSRange(location: opener.end, length: caret - opener.end))
        guard typed.rangeOfCharacter(from: CharacterSet(charactersIn: "[]#|\n\r")) == nil else { return nil }
        let query = typed.trimmingCharacters(in: CharacterSet(charactersIn: "/")).trimmed
        self.query = query.removingPercentEncoding ?? query
        embed = opener.location > 0 && text.character(at: opener.location - 1) == 33
        let tail = source.slice(NSRange(location: caret, length: min(1024, text.length - caret)))
        let following = tail.prefix { $0 != "\n" && $0 != "\r" && $0 != "[" }
        var end = caret
        if let close = following.range(of: "]]") {
            let rest = following[..<close.lowerBound]
            suffix = String(rest.drop(while: { $0 != "#" && $0 != "|" }))
            end += String(rest).units + 2
        } else {
            suffix = ""
            if following.first == "]" { end += 1 }
        }
        range = NSRange(location: opener.location, length: end - opener.location)
    }

    package func link(to entry: Entry) -> String {
        let label = entry.title
        let useAlias =
            !embed && suffix.isEmpty && !label.isEmpty
            && label.rangeOfCharacter(from: CharacterSet(charactersIn: "[]|\n\r")) == nil
        return "[[/\(entry.path.wikiComponent)\(useAlias ? "|" + label : suffix)]]"
    }
}
