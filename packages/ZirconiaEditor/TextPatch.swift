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

    // NSTextStorage reports the union of the character and attribute edits.
    // A heading can include both trailing asterisks on every single key.
    // Prefer the input system's requested range if it explains all the text.
    private func characters(in display: String, requested: Self?) -> Self? {
        guard range.length > 0, !text.isEmpty else { return self }
        let original = display.slice(range)
        if let requested, requested.range.location >= range.location,
            requested.range.end <= range.end
        {
            let local = NSRange(
                location: requested.range.location - range.location,
                length: requested.range.length)
            if original.replacing(local, with: requested.text).utf8.elementsEqual(text.utf8) {
                return requested
            }
        }
        guard let delta = Self.difference(from: original, to: text) else { return nil }
        return Self(NSRange(location: range.location + delta.range.location, length: delta.range.length), delta.text)
    }

    /// Each patch refers to the display after the previous patch. Replaying
    /// separately keeps any hidden Markdown *between* corrections intact.
    package static func reconcile(
        _ patches: [Self], result: String, requested: Self? = nil, in projection: inout Projection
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
            guard let edit = first.characters(in: projection.display, requested: requested) else { return [] }
            return [replay(edit, on: &projection)]
        }
        if patches.count > 1 {
            var candidate = projection
            var mapped = [Self]()
            var valid = true
            for patch in patches {
                guard patch.range == patch.range.clamped(to: candidate.display.units) else {
                    valid = false
                    break
                }
                if let edit = patch.characters(in: candidate.display, requested: nil) {
                    mapped.append(replay(edit, on: &candidate))
                }
            }
            if valid && candidate.display.utf8.elementsEqual(result.utf8) {
                projection = candidate
                return mapped
            }
        }
        guard let fallback = difference(from: projection.display, to: result) else { return [] }
        return [replay(fallback, on: &projection)]
    }
}
