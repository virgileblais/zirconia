import Foundation

/// Preserve the original fence spelling and metadata. Lengthen both fences if
/// an edit introduces a line that might otherwise terminate the block.
enum DiagramFence {
    static func wrap(_ text: String, original: String? = nil) -> String {
        let first = original?.prefix(while: { !$0.isNewline }).description ?? "```mermaid"
        let last = original?.components(separatedBy: "\n").last ?? "```"
        let marker: Character = first.first == "~" ? "~" : "`"
        let opening = first.prefix(while: { $0 == marker })
        let longest = text.split(separator: "\n").reduce(0) { count, line in
            max(count, line.drop(while: { $0.isWhitespace }).prefix(while: { $0 == marker }).count)
        }
        let extra = String(repeating: String(marker), count: max(0, longest + 1 - opening.count))
        return extra + first + "\n" + text + "\n" + (extra.isEmpty ? last : String(opening) + extra)
    }
}
