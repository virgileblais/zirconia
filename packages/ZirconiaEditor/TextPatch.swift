import Foundation
import ZirconiaShared

package struct TextPatch {
    package let range: NSRange
    package let text: String

    package init(_ range: NSRange, _ text: String) {
        self.range = range
        self.text = text
    }

    // Used only when the input system doesn't supply matching ranges.
    // Never split two emoji that share just one half of a surrogate pair.
    private static func difference(from old: String, to new: String) -> Self? {
        let before = old.ns
        let after = new.ns
        let limit = min(before.length, after.length)
        var start = 0
        while start < limit && before.character(at: start) == after.character(at: start) { start += 1 }
        if start == limit && before.length == after.length { return nil }
        var tail = 0
        while tail < limit - start
            && before.character(at: before.length - tail - 1) == after.character(at: after.length - tail - 1)
        { tail += 1 }
        if start > 0 && start < before.length && CFStringIsSurrogateLowCharacter(before.character(at: start)) {
            start -= 1
        }
        if tail > 0 && CFStringIsSurrogateLowCharacter(before.character(at: before.length - tail)) { tail -= 1 }
        return Self(
            NSRange(location: start, length: before.length - start - tail),
            after.substring(with: NSRange(location: start, length: after.length - start - tail)))
    }

    /// Each patch refers to the display after the previous patch. Replaying
    /// separately keeps any hidden Markdown *between* corrections intact.
    package static func reconcile(
        _ patches: [Self], result: String, in projection: inout Projection
    ) -> [Self] {
        func replay(_ patch: Self, on view: inout Projection) -> Self {
            let raw = view.editingRange(patch.range)
            view.apply(raw: raw, shown: patch.range, text: patch.text)
            return Self(raw, patch.text)
        }
        if patches.count == 1, let first = patches.first,
            first.range == first.range.clamped(to: projection.display.units),
            projection.display.units + first.text.units - first.range.length == result.units
        {
            return [replay(first, on: &projection)]
        }
        if patches.count > 1 {
            var candidate = projection
            var mapped = [Self]()
            for patch in patches {
                guard patch.range == patch.range.clamped(to: candidate.display.units) else { break }
                mapped.append(replay(patch, on: &candidate))
            }
            if mapped.count == patches.count && candidate.display.utf8.elementsEqual(result.utf8) {
                projection = candidate
                return mapped
            }
        }
        guard let fallback = difference(from: projection.display, to: result) else { return [] }
        return [replay(fallback, on: &projection)]
    }
}
