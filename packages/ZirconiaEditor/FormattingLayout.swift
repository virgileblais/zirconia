import CoreGraphics
import Foundation

package enum FormattingTool: String, CaseIterable {
    case text, font, bold, italic, underline, textColor, highlight, strike, code, superscript, subscriptText
    case link, quote, list, table, mermaid, attachment, width
    case callout, codeBlock, divider
    case separator, spacer

    package var isLayoutItem: Bool { self == .separator || self == .spacer }

    package static let standard: [Self] = [
        .text, .font, .bold, .italic, .underline, .textColor, .highlight, .list,
    ]
    private static let previousStandard: [Self] = [
        .text, .separator, .font, .bold, .italic, .textColor, .highlight, .strike, .code, .superscript, .subscriptText,
        .separator, .link, .quote, .list, .table, .mermaid, .attachment, .separator, .width,
    ]

    package static let layoutVersion = 3

    package static func restore(_ saved: [String]?, version: Int = layoutVersion) -> [Self] {
        guard let saved else { return standard }
        var seen = Set<Self>()
        var order = saved.compactMap(Self.init(rawValue:)).filter { $0.isLayoutItem || seen.insert($0).inserted }
        if version == 0 {
            // In 3.0 dividers were implicit. Mermaid lived in the Embed menu.
            if let embed = order.firstIndex(of: .attachment), !order.contains(.mermaid) {
                order.insert(.mermaid, at: embed)
            }
            var result = [Self]()
            for item in order {
                if !result.isEmpty && (result.last == .text || item == .link || item == .width) {
                    result.append(.separator)
                }
                result.append(item)
            }
            order = result
        }
        // Upgrade existing inline formatting groups while respecting a
        // deliberately empty strip or a strip with only navigation tools.
        let inline: Set<Self> = [.bold, .italic, .highlight, .strike, .code, .superscript, .subscriptText]
        if version < 2, let group = order.firstIndex(where: inline.contains) {
            if !order.contains(.font) { order.insert(.font, at: group) }
            if !order.contains(.textColor) {
                order.insert(.textColor, at: order.firstIndex(of: .highlight) ?? group + 1)
            }
        }
        return version < 3 && order == previousStandard ? standard : order
    }

    package var title: String {
        switch self {
        case .text: return "Paragraph Style"
        case .font: return "Font"
        case .textColor: return "Text Color"
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .underline: return "Underline"
        case .highlight: return "Highlight"
        case .strike: return "Strikethrough"
        case .code: return "Inline Code"
        case .superscript: return "Superscript"
        case .subscriptText: return "Subscript"
        case .link: return "Link…"
        case .quote: return "Block Quote"
        case .list: return "List"
        case .table: return "Table"
        case .mermaid: return "Mermaid Diagram"
        case .attachment: return "Embed"
        case .width: return "Full Page Width"
        case .callout: return "Callout…"
        case .codeBlock: return "Code Block"
        case .divider: return "Horizontal Rule"
        case .separator: return "Divider"
        case .spacer: return "Spacer"
        }
    }

    package var symbol: String {
        switch self {
        case .text: return "textformat"
        case .font: return "textformat.alt"
        case .textColor: return "character"
        case .bold: return "bold"
        case .italic: return "italic"
        case .underline: return "underline"
        case .highlight: return "highlighter"
        case .strike: return "strikethrough"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .codeBlock: return "terminal"
        case .superscript: return "textformat.superscript"
        case .subscriptText: return "textformat.subscript"
        case .link: return "link"
        case .quote: return "text.quote"
        case .list: return "list.bullet"
        case .table: return "tablecells"
        case .mermaid: return "flowchart"
        case .attachment: return "paperclip"
        case .width: return "arrow.left.and.right"
        case .callout: return "quote.bubble"
        case .divider: return "minus"
        case .separator: return "rectangle.split.2x1"
        case .spacer: return "arrow.left.and.line.vertical.and.arrow.right"
        }
    }
}

package struct FormattingLayout {
    package static let height: CGFloat = 36
    package typealias Tool = FormattingTool
    package struct Slot {
        package let index: Int
        package let tool: Tool
        package let frame: CGRect
    }
    package enum Destination: Equatable {
        case insert(Int)
        case remove
    }
    package let tools: [Tool]
    package let slots: [Slot]
    package let more: CGRect
    package let overflow: [Tool]
    package var width: CGFloat { more.maxX + 8 }

    package init(tools: [Tool], available: CGFloat = .greatestFiniteMagnitude) {
        self.tools = tools
        let compact = available < 320
        let step: CGFloat = compact ? 29 : 32
        func buttonWidth(_ tool: Tool) -> CGFloat {
            switch tool {
            case .text: compact ? 53 : 63
            case .list: step + 11
            case .separator: 12
            case .spacer: 24
            default: step
            }
        }

        // Protect the most useful actions when the window is narrow.
        // Only spend spare space on layout items, and keep each visible
        // slot's original index so equal spacers can move independently.
        let actions = tools.indices.filter { !tools[$0].isLayoutItem }
        let priority = actions.filter {
            let tool = tools[$0]
            return tool == .highlight || tool == .width || (tool == .mermaid && available >= 240)
        }
        var remaining = available - 16 - step
        var shown = Set<Int>()
        for index in priority + actions where !shown.contains(index) {
            let w = buttonWidth(tools[index])
            if w <= remaining {
                shown.insert(index)
                remaining -= w
            }
        }
        var i = 0
        while i < tools.count {
            guard tools[i].isLayoutItem else {
                i += 1
                continue
            }
            let start = i
            while i < tools.count && tools[i].isLayoutItem { i += 1 }
            // An overflowed group should not leave its dividers behind.
            guard (start == 0 || shown.contains(start - 1)) && (i == tools.count || shown.contains(i)) else {
                continue
            }
            for index in start..<i {
                let w = buttonWidth(tools[index])
                guard w <= remaining else { break }
                shown.insert(index)
                remaining -= w
            }
        }
        var x: CGFloat = 8
        var visible = [Slot]()
        for index in tools.indices where shown.contains(index) {
            let tool = tools[index]
            let w = buttonWidth(tool)
            let frame = CGRect(x: x, y: 3, width: w, height: 30)
            visible.append(Slot(index: index, tool: tool, frame: frame))
            x += w
        }
        slots = visible
        more = CGRect(x: x, y: 3, width: step, height: 30)
        overflow =
            actions.filter { !shown.contains($0) }.map { tools[$0] }
            + Tool.allCases.filter { !$0.isLayoutItem && !Tool.standard.contains($0) && !tools.contains($0) }
    }

    package func destination(at point: CGPoint) -> Destination {
        let bounds = CGRect(x: 0, y: 0, width: width, height: Self.height)
        guard bounds.insetBy(dx: -6, dy: -6).contains(point) else { return .remove }
        return .insert(slots.firstIndex(where: { point.x < $0.frame.midX }) ?? slots.count)
    }

    package func placing(_ tool: Tool, moving source: Int? = nil, at destination: Destination) -> [Tool] {
        let original = source ?? (tool.isLayoutItem ? nil : tools.firstIndex(of: tool))
        if let original, !tools.indices.contains(original) || tools[original] != tool { return tools }
        var result = tools
        switch destination {
        case .remove:
            if let original { result.remove(at: original) }
        case .insert(let gap):
            // Adjacent visible slots can straddle hidden commands. Dropping
            // on either side of the source should preserve their order.
            if let original, let position = slots.firstIndex(where: { $0.index == original }),
                gap == position || gap == position + 1
            {
                return tools
            }
            var index = gap <= 0 ? 0 : (gap <= slots.count ? slots[gap - 1].index + 1 : tools.count)
            if let original {
                result.remove(at: original)
                if original < index { index -= 1 }
            }
            result.insert(tool, at: index)
        }
        return result
    }
}
