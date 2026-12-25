import Foundation
import ZirconiaCore

package struct PreparedSource {
    package static let liveLimit = 1_048_576
    package let large: Bool
    package let model: Markdown
    package let lines: LineIndex
    package init(_ source: String, markdown: Bool) {
        large = source.utf8.count > Self.liveLimit
        lines = LineIndex(source)
        if markdown && large {
            model = Markdown(title: Markdown.firstTitle(source))
        } else {
            model = markdown ? ((try? .parse(source)) ?? Markdown()) : Markdown()
        }
    }
}
