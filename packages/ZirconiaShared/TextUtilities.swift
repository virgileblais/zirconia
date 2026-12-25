import Foundation

extension NSRange {
    package var end: Int { location + length }
    package func clamped(to count: Int) -> NSRange {
        let a = min(max(location, 0), count)
        return NSRange(location: a, length: max(0, min(length, count - a)))
    }
    package func includes(_ offset: Int) -> Bool { offset >= location && offset < end }
}

extension String {
    package var ns: NSString { self as NSString }
    package var units: Int { utf16.count }
    package var ext: String { ns.pathExtension.lowercased() }
    // Keep ordinary names readable. Only escape characters that have structural
    // meaning in a wiki target or collide with percent decoding.
    package var wikiComponent: String {
        var allowed = CharacterSet(charactersIn: "%#|[]").union(.controlCharacters).inverted
        allowed.remove(charactersIn: "\\")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
    package var supportsSourcePreview: Bool { ["svg", "obj", "stl", "rtf"].contains(ext) }
    package var parentPath: String { ns.deletingLastPathComponent }
    package var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    package func slice(_ range: NSRange) -> String { ns.substring(with: range.clamped(to: units)) }
    package func replacing(_ range: NSRange, with text: String) -> String {
        ns.replacingCharacters(in: range.clamped(to: units), with: text)
    }
    package func line(at offset: Int) -> NSRange {
        ns.lineRange(for: NSRange(location: min(max(offset, 0), units), length: 0))
    }
}
