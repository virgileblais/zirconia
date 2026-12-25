import Foundation

extension NSRange {
    var end: Int { location + length }
    func clamped(to count: Int) -> NSRange {
        let a = min(max(location, 0), count)
        return NSRange(location: a, length: max(0, min(length, count - a)))
    }
    func includes(_ offset: Int) -> Bool { offset >= location && offset < end }
}

extension String {
    var ns: NSString { self as NSString }
    var units: Int { utf16.count }
    var ext: String { ns.pathExtension.lowercased() }
    // Keep ordinary names readable. Only escape characters that have structural
    // meaning in a wiki target or collide with percent decoding.
    var wikiComponent: String {
        var allowed = CharacterSet(charactersIn: "%#|[]").union(.controlCharacters).inverted
        allowed.remove(charactersIn: "\\")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
    var supportsSourcePreview: Bool { ["svg", "obj", "stl", "rtf"].contains(ext) }
    var parentPath: String { ns.deletingLastPathComponent }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func slice(_ range: NSRange) -> String { ns.substring(with: range.clamped(to: units)) }
    func replacing(_ range: NSRange, with text: String) -> String {
        ns.replacingCharacters(in: range.clamped(to: units), with: text)
    }
    func line(at offset: Int) -> NSRange {
        ns.lineRange(for: NSRange(location: min(max(offset, 0), units), length: 0))
    }
}
