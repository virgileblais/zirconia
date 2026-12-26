import Foundation
import ZirconiaCore
import ZirconiaShared

/// A name entered explicitly in the file tree. Moving a file or editing an
/// existing heading never synthesizes a new title.
package struct FileRename {
    package let name: String
    package let title: String?

    package init(_ item: Entry, to proposed: String) {
        var name = proposed.trimmed
        if !item.directory && name.ext.isEmpty && !item.name.ext.isEmpty {
            name += "." + item.name.ns.pathExtension
        }
        self.name = name
        title = Self.initialTitle(item, name)
    }

    private static func initialTitle(_ item: Entry, _ name: String) -> String? {
        guard !item.directory, FileKind(item.name) == .markdown, FileKind(name) == .markdown else { return nil }
        let untitled = #"(?i)^untitled(?:-\d+)?$"#
        let stem = name.ns.deletingPathExtension
        guard item.name.ns.deletingPathExtension.range(of: untitled, options: .regularExpression) != nil,
            stem.range(of: untitled, options: .regularExpression) == nil
        else { return nil }
        let title = stem.split { $0.isWhitespace || $0 == "-" || $0 == "_" }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        return title.isEmpty ? nil : title
    }

    package func initialHeading(in source: String) throws -> TextPatch? {
        guard let title else { return nil }
        let model = try Markdown.parse(source)
        guard model.title == nil, !model.headings.contains(where: { $0.level == 1 && !$0.title.trimmed.isEmpty })
        else { return nil }
        let start = model.blocks.first(where: { $0.kind == "meta" })?.end ?? 0
        var end = start
        source.ns.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        let first = NSRange(location: start, length: end - start)
        if source.slice(first).trimmed == "#" { return TextPatch(first, "# \(title)") }
        let newline = start > 0 && start == source.units && !source.hasSuffix("\n") ? "\n" : ""
        return TextPatch(NSRange(location: start, length: 0), newline + "# \(title)\n\n")
    }
}
