import AppKit
import ZirconiaCore
import ZirconiaShared

/// A display-only view of the top-level fields the Markdown parser found.
/// Keep the source slices for nested values that the search catalog flattens.
private struct FrontmatterItem {
    let key: String
    let value: String
    let isTag: Bool

    init(_ field: Property, header: NSString) {
        key = Self.unquote(field.key)
        isTag = ["tag", "tags"].contains(key.lowercased())
        if !field.complex {
            let raw = field.value
            if raw.hasPrefix("[") && raw.hasSuffix("]") {
                let list = Self.items(in: raw.dropFirst().dropLast())
                value = list.map { [isTag] in Self.join($0, tags: isTag) } ?? raw
            } else if isTag, raw.contains(","), let list = Self.items(in: raw[...]) {
                value = Self.join(list, tags: true)
            } else {
                value = Self.join([raw], tags: isTag)
            }
            return
        }
        let original = header.substring(with: field.range)
        let lines = String(original.drop(while: { $0 != ":" }).dropFirst()).components(separatedBy: "\n")
        let first = lines[0].trimmed
        let rest = lines.dropFirst().map { $0.trimmingCharacters(in: .newlines) }
        let nonempty = rest.filter { !$0.trimmed.isEmpty }
        if first.isEmpty && !nonempty.isEmpty && nonempty.allSatisfy({ $0.trimmed.hasPrefix("- ") }) {
            value = Self.join(nonempty.map { String($0.trimmed.dropFirst(2)) }, tags: isTag)
            return
        }
        let indent = nonempty.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        let body = rest.map { String($0.dropFirst(indent)) }
        switch first {
        case "|", "|-", "|+", "": value = body.joined(separator: "\n")
        case ">", ">-", ">+": value = body.joined(separator: " ")
        default: value = ([first] + body).joined(separator: "\n")
        }
    }

    private static func unquote(_ value: String) -> String {
        if value.hasPrefix("\""), let text = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) {
            return text
        }
        if value.count >= 2, value.first == "'", value.last == "'" {
            return value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
        }
        return value
    }

    // A comma inside a quoted label belongs to that label. Leave more complex
    // flow collections intact so that nested data is never split into tags.
    private static func items(in text: Substring) -> [String]? {
        var items = [String]()
        var token = ""
        var quote: Character?
        var remaining = text
        while let ch = remaining.popFirst() {
            if let current = quote {
                let escaped = current == "\"" && ch == "\\"
                let doubled = current == "'" && ch == "'" && remaining.first == "'"
                if escaped || doubled, let next = remaining.popFirst() {
                    token.append(ch)
                    token.append(next)
                    continue
                }
                if ch == current { quote = nil }
            } else if ch == "," {
                items.append(token.trimmed)
                token = ""
                continue
            } else if token.isEmpty && ch.isWhitespace {
                continue
            } else if token.isEmpty && (ch == "\"" || ch == "'") {
                quote = ch
            } else if "[{".contains(ch) {
                return nil
            }
            token.append(ch)
        }
        guard quote == nil else { return nil }
        if !token.trimmed.isEmpty { items.append(token.trimmed) }
        return items
    }

    private static func join(_ items: [String], tags: Bool) -> String {
        items.map { item in
            let value = unquote(item)
            return tags && !value.isEmpty && !value.hasPrefix("#") ? "#" + value : value
        }.joined(separator: tags ? "  " : " · ")
    }
}

/// The card and the note have independent viewports. Only the card's values
/// scroll, so the heading stays in place on notes with many properties.
final class FrontmatterPanel: Panel {
    let header: String
    let glass = Glass(radius: 20)
    private let icon = iconView("list.bullet.rectangle", .mutedInk, 15)
    private let title = label("Properties", 13, .semibold)
    private let divider = Panel(fill: .separatorColor)
    private let scroll = NSScrollView()
    let values = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    private var measuredWidth: CGFloat = 0
    private var measuredHeight: CGFloat = 0

    init(header: String, fields: [Property]) {
        self.header = header
        super.init(frame: .zero)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Front matter")
        glass.pin(to: self)
        glass.content.clipsToBounds = true
        glass.content.add(icon, title, divider, scroll)
        values.setAccessibilityLabel("Properties")
        values.isEditable = false
        values.isSelectable = true
        values.drawsBackground = false
        values.usesAdaptiveColorMappingForDarkAppearance = false
        values.textContainerInset = .zero
        values.textContainer?.lineFragmentPadding = 0
        values.textContainer?.widthTracksTextView = true
        values.isHorizontallyResizable = false
        values.isVerticallyResizable = true
        values.minSize = .zero
        values.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        values.textStorage?.setAttributedString(Self.render(header: header, fields: fields))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = values
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func render(header: String, fields: [Property]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let source = header.ns
        let key = NSMutableParagraphStyle()
        key.paragraphSpacing = 2
        let value = NSMutableParagraphStyle()
        value.lineSpacing = 2
        value.paragraphSpacing = 12
        for (index, field) in fields.enumerated() {
            let item = FrontmatterItem(field, header: source)
            result.append(
                NSAttributedString(
                    string: item.key + "\n",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: NSColor.mutedInk,
                        .paragraphStyle: key,
                    ]))
            result.append(
                NSAttributedString(
                    string: (item.value.isEmpty ? "—" : item.value) + (index + 1 < fields.count ? "\n" : ""),
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 13),
                        .foregroundColor: item.isTag ? NSColor.azure : .labelColor,
                        .paragraphStyle: value,
                    ]))
        }
        return result
    }

    /// Return the space left for TextKit, including the editor's own margins.
    func position(in size: NSSize) -> CGFloat {
        let inset: CGFloat = size.width < 640 ? 8 : 14
        let width = min(268, max(168, floor(size.width * 0.24)), size.width - inset - 240)
        isHidden = width < 136 || size.height < 96
        guard !isHidden else { return size.width }
        let padding: CGFloat = width < 190 ? 12 : 16
        let inner = width - 2 * padding
        if inner != measuredWidth, let layout = values.layoutManager, let container = values.textContainer {
            values.setFrameSize(NSSize(width: inner, height: 1))
            layout.ensureLayout(for: container)
            measuredWidth = inner
            measuredHeight = ceil(layout.usedRect(for: container).maxY) + 2
        }
        let height = min(size.height - 2 * inset, 50 + measuredHeight + padding)
        place(size.width - width - inset, inset, width, height)
        icon.place(padding, 11, 17, 18)
        title.place(padding + 24, 10, inner - 24, 19)
        divider.place(padding, 38, inner, 1)
        scroll.place(padding, 50, inner, height - 50 - padding)
        values.place(0, 0, inner, measuredHeight)
        return frame.minX - 6
    }
}
