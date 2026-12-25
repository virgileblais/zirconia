import Foundation
import ZirconiaShared

package struct MediaTarget: Equatable {
    package var file: String
    package var fragment: String
    package var start: Double?
    package var stop: Double?
    package var isRemote: Bool { file.lowercased().hasPrefix("https://") || file.lowercased().hasPrefix("http://") }

    // Try this only after resolving local paths. A file named example.com
    // in the current folder must still win over the website.
    package static func externalURL(_ input: String) -> URL? {
        let value = input.trimmed
        let lower = value.lowercased()
        if lower.hasPrefix("mailto:") { return URL(string: value) }
        let explicit = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        guard !value.isEmpty, !value.contains("\\"), !value.contains(where: { $0.isNewline }),
            let url = URL(string: explicit ? value : "https://" + value),
            let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        else { return nil }
        if explicit { return url }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let suffix = labels.last, suffix.count >= 2,
            suffix.allSatisfy(\.isLetter) || suffix.hasPrefix("xn--"),
            labels.allSatisfy({ label in
                !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                    && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            }), FileKind(host, inferType: false) == .other
        else { return nil }
        return url
    }

    package init(_ raw: String) {
        let parts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        file = parts.first.map(String.init) ?? ""
        let anchor = parts.count > 1 ? String(parts[1]) : ""
        fragment = anchor.removingPercentEncoding ?? anchor
        if fragment.hasPrefix("t=") {
            let times = fragment.dropFirst(2).split(separator: ",", maxSplits: 1)
            start = times.first.flatMap { Self.seconds(String($0)) }
            if times.count > 1, let end = Self.seconds(String(times[1])), end > (start ?? 0) { stop = end }
        }
    }

    package static func seconds(_ s: String) -> Double? {
        let digits = s.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "s")).split(
            separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(digits.count) else { return nil }
        var seconds: Double = 0
        for part in digits {
            guard let n = Double(part), n.isFinite && n >= 0 else { return nil }
            seconds = seconds * 60 + n
        }
        return seconds.isFinite && seconds < 1e9 ? seconds : nil
    }
}
