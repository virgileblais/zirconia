import Foundation

enum FormattingTool: String, CaseIterable {
    case text, bold, italic, highlight, strike, code, superscript, subscriptText
    case link, quote, list, table, mermaid, attachment, width
    case callout, codeBlock, divider

    static let standard: [Self] = [
        .text, .bold, .italic, .highlight, .strike, .code, .superscript, .subscriptText,
        .link, .quote, .list, .table, .mermaid, .attachment, .width,
    ]

    static func restore(_ saved: [String]?) -> [Self] {
        guard let saved else { return standard }
        var seen = Set<Self>()
        return saved.compactMap(Self.init(rawValue:)).filter { seen.insert($0).inserted }
    }

    var title: String {
        switch self {
        case .text: return "Paragraph Style"
        case .bold: return "Bold"
        case .italic: return "Italic"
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
        case .divider: return "Divider"
        }
    }

    var symbol: String {
        switch self {
        case .text: return "textformat"
        case .bold: return "bold"
        case .italic: return "italic"
        case .highlight: return "highlighter"
        case .strike: return "strikethrough"
        case .code, .codeBlock: return "chevron.left.forwardslash.chevron.right"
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
        }
    }
}

struct FormattingLayout {
    static let height: CGFloat = 36
    typealias Tool = FormattingTool
    struct Slot {
        let tool: Tool
        let frame: CGRect
    }
    enum Destination: Equatable {
        case insert(Int)
        case remove
    }
    let tools: [Tool]
    let slots: [Slot]
    let separators: [CGFloat]
    let more: CGRect
    let overflow: [Tool]
    var width: CGFloat { more.maxX + 8 }

    init(tools: [Tool], available: CGFloat = .greatestFiniteMagnitude) {
        self.tools = tools
        let compact = available < 320
        let step: CGFloat = compact ? 29 : 32
        func buttonWidth(_ tool: Tool) -> CGFloat {
            switch tool {
            case .text: compact ? 53 : 63
            case .list: step + 11
            default: step
            }
        }
        func separator(_ prior: Tool?, _ tool: Tool) -> CGFloat {
            !compact && prior != nil && (prior == .text || tool == .link || tool == .width) ? 10 : 0
        }

        // Reserve space for primary actions without changing the saved order.
        var remaining = tools.filter { $0 == .highlight || $0 == .width || ($0 == .mermaid && available >= 240) }
        var x: CGFloat = 8
        var visible = [Slot]()
        var lines = [CGFloat]()
        var hidden = [Tool]()
        for tool in tools {
            let priority = remaining.first == tool
            if priority { remaining.removeFirst() }
            let w = buttonWidth(tool)
            let gap = separator(visible.last?.tool, tool)
            var required = x + gap + w + step + 8
            if !priority {
                var prior = tool
                for other in remaining {
                    required += separator(prior, other) + buttonWidth(other)
                    prior = other
                }
            }
            guard required <= available else {
                hidden.append(tool)
                continue
            }
            if gap > 0 { lines.append(x + 4) }
            x += gap
            visible.append(Slot(tool: tool, frame: CGRect(x: x, y: 3, width: w, height: 30)))
            x += w
        }
        slots = visible
        separators = lines
        more = CGRect(x: x, y: 3, width: step, height: 30)
        overflow =
            hidden
            + Tool.allCases.filter { !Tool.standard.contains($0) && !tools.contains($0) }
    }

    func destination(at point: CGPoint) -> Destination {
        let bounds = CGRect(x: 0, y: 0, width: width, height: Self.height)
        guard bounds.insetBy(dx: -6, dy: -6).contains(point) else { return .remove }
        return .insert(slots.firstIndex(where: { point.x < $0.frame.midX }) ?? slots.count)
    }

    func placing(_ tool: Tool, at destination: Destination) -> [Tool] {
        var result = tools.filter { $0 != tool }
        if case .insert(let gap) = destination {
            // A visible gap can straddle several hidden tools. Preserve their
            // order when a drag ends on either side of its original button.
            if let original = slots.firstIndex(where: { $0.tool == tool }),
                gap == original || gap == original + 1
            {
                return tools
            }
            let index: Int
            if gap <= 0 {
                index = 0
            } else if gap <= slots.count, let previous = result.firstIndex(of: slots[gap - 1].tool) {
                index = previous + 1
            } else {
                index = result.count
            }
            result.insert(tool, at: index)
        }
        return result
    }
}
