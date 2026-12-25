import Foundation
import ZirconiaCore
import ZirconiaShared

extension Block {
    fileprivate var labelWithoutSize: String {
        label.replacingOccurrences(of: #"(^|\|)\d+(x\d+)?$"#, with: "", options: .regularExpression)
    }

    /// Markdown alt text or a wiki alias. The parser uses the link target
    /// as the label for a wiki embed without an explicit caption.
    package var embedCaption: String? {
        guard !label.isEmpty, label.trimmed != target else { return nil }
        let caption = labelWithoutSize.trimmed
        return caption.isEmpty ? nil : caption
    }
}

/// Keep the original link spelling and caption when changing presentation.
/// Sizes are stored in points. Width zero means to follow the note width.
package struct EmbedMarkup {
    package let block: Block
    package let original: String
    package init(block: Block, original: String) {
        self.block = block
        self.original = original
    }

    package func clippedTarget(start: String, end: String) throws -> String {
        let from = MediaTarget.seconds(start)
        let to = MediaTarget.seconds(end)
        guard start.trimmed.isEmpty || from != nil,
            end.trimmed.isEmpty || (to ?? 0) > (from ?? 0)
        else { throw AppError("Enter a valid start and a later end time.") }
        let media = MediaTarget(block.target)
        if from == media.start && to == media.stop { return block.target }
        guard from != nil || to != nil else { return media.file }
        return media.file + "#t=" + String(from ?? 0) + (to.map { "," + String($0) } ?? "")
    }

    package func resized(width: Int, height: Int, destination: String? = nil) -> String {
        let width = min(9999, max(0, width))
        let height = min(1600, max(0, height))
        let size = width > 0 || height > 0 ? "|\(width)" + (height > 0 ? "x\(height)" : "") : ""
        let destination = destination ?? block.target
        let caption = block.labelWithoutSize
        if original.hasPrefix("![[") {
            let alias = original.contains("|") && !caption.isEmpty ? "|" + caption : ""
            return "![[\(destination)\(alias)\(size)]]"
        }
        let start = "![\(caption)\(size)]"
        if destination == block.target, original.hasPrefix("![\(block.label)]") {
            return start + original.dropFirst(block.label.count + 3)
        }
        let url = destination.replacingOccurrences(of: " ", with: "%20")
        return "\(start)(\(url))"
    }
}
