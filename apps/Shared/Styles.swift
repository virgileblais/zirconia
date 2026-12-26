import ZirconiaCore
import ZirconiaEditor
import ZirconiaShared

#if os(macOS)
    import AppKit
    typealias NoteTraits = NSFontTraitMask
    typealias NoteFont = NSFont
    typealias NoteInk = NSColor
    typealias NoteFonts = NSFontManager
#else
    import UIKit
    typealias NoteTraits = UIFontDescriptor.SymbolicTraits
    typealias NoteFont = UIFont
    typealias NoteInk = UIColor
    extension NoteTraits {
        static let boldFontMask = NoteTraits.traitBold
        static let italicFontMask = NoteTraits.traitItalic
    }
    struct NoteFonts {
        static let shared = NoteFonts()
        func traits(of font: UIFont) -> NoteTraits { font.fontDescriptor.symbolicTraits }
        func convert(_ font: UIFont, toHaveTrait traits: NoteTraits) -> UIFont {
            let combined = font.fontDescriptor.symbolicTraits.union(traits)
            guard let descriptor = font.fontDescriptor.withSymbolicTraits(combined) else { return font }
            return UIFont(descriptor: descriptor, size: font.pointSize)
        }
        func font(withFamily family: String, traits: NoteTraits, weight: Int, size: CGFloat) -> UIFont? {
            UIFont.fontNames(forFamilyName: family).first.flatMap { UIFont(name: $0, size: size) }
        }
    }
#endif

/// Ask TextKit for the usable line width on every layout pass, including
/// after a resize, zoom, or a change in the space left by Properties.
private final class HorizontalRule: NSTextAttachment {
    private let baseline: CGFloat

    init(font: NoteFont) {
        baseline = floor(font.capHeight / 2)
        super.init(data: nil, ofType: nil)
        let size = CGSize(width: 1, height: 1)
        #if os(macOS)
            image = NSImage(size: size, flipped: false) { rect in
                NSColor.tertiaryLabelColor.setFill()
                rect.fill()
                return true
            }
        #else
            image = UIGraphicsImageRenderer(size: size).image { context in
                UIColor.tertiaryLabel.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            accessibilityLabel = "Horizontal rule"
        #endif
    }
    required init?(coder: NSCoder) { fatalError() }

    override func attachmentBounds(
        for textContainer: NSTextContainer?, proposedLineFragment line: CGRect,
        glyphPosition position: CGPoint, characterIndex index: Int
    ) -> CGRect {
        let padding = textContainer?.lineFragmentPadding ?? 0
        let width = max(1, line.maxX - max(position.x, line.minX + padding) - padding)
        return CGRect(x: 0, y: baseline, width: width, height: 1)
    }
}

enum CodeInk {
    // Regex passes are confined to visible plain-text ranges or a single fence.
    // Strings and comments have precedence over keyword and number matches.
    private static let keyword = try! NSRegularExpression(
        pattern:
            #"\b(abstract|actor|and|as|async|await|break|case|catch|class|const|continue|def|defer|do|elif|else|end|enum|except|export|extends|extension|false|final|finally|fn|for|from|func|function|guard|if|impl|import|in|interface|is|let|match|mod|mut|new|nil|none|not|null|of|or|override|pass|private|protocol|pub|public|raise|return|self|static|struct|super|switch|this|throw|throws|trait|true|try|type|typeof|unsafe|use|var|void|where|while|with|yield|select|group|by|having|join|order|insert|update|create|table|delete|limit|asc|desc|into|values)\b"#,
        options: [.caseInsensitive])
    private static let number = try! NSRegularExpression(pattern: #"\b(0[xX][A-Fa-f0-9]+|\d+(\.\d+)?)\b"#)
    private static let type = try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]*\b|\b\w+(?=\s*\()"#)
    private static let tags = try! NSRegularExpression(pattern: #"</?[A-Za-z][^<>\n]*>|(?<![\w-])[\w-]+(?=:\s)"#)
    private static let hashComment = try! NSRegularExpression(
        pattern: ##"("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`\n]*`)|#[^\n]*"##)
    private static let slashComment = try! NSRegularExpression(
        pattern: #"("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`\n]*`)|//[^\n]*|/\*[\s\S]*?\*/|<!--[^>]*-->"#)
    private static let sqlComment = try! NSRegularExpression(
        pattern: #"('(?:''|[^'\n])*'|"[^"\n]*")|--[^\n]*|/\*[\s\S]*?\*/"#)
    private static let mermaidComment = try! NSRegularExpression(pattern: #"("[^"\n]*")|%%[^\n]*"#)
    private static let diagram = try! NSRegularExpression(
        pattern:
            #"(?i)\b(flowchart|graph|sequenceDiagram|classDiagram|stateDiagram|erDiagram|journey|gantt|timeline|mindmap|subgraph|direction|participant|actor|note|style|classDef|LR|TB|TD|RL|BT)\b|[-=.]+>{1,2}"#
    )

    static func color(_ t: NSMutableAttributedString, range: NSRange, language: String) {
        guard range.length > 0, range.end <= t.length else { return }
        let s = t.string
        let lang = language.lowercased()
        var pass: [(NSRegularExpression, NoteInk)] = [
            (tags, .adaptive(0x166472, 0x7BD6E4)),
            (type, .adaptive(0x2464BA, 0x8AB7FF)),
            (keyword, .adaptive(0xA1288B, 0xEC8BD5)),
            (number, .adaptive(0x86500C, 0xF3C773)),
        ]
        if lang == "mermaid" { pass.append((diagram, .adaptive(0x186779, 0x71DADB))) }
        for (rule, ink) in pass {
            rule.enumerateMatches(in: s, range: range) { match, _, _ in
                if let match { t.addAttribute(.foregroundColor, value: ink, range: match.range) }
            }
        }
        let comments: NSRegularExpression
        switch lang {
        case "py", "python", "toml", "yaml", "yml", "sh", "bash", "zsh", "r", "rb", "ruby", "shell", "ini":
            comments = hashComment
        case "sql": comments = sqlComment
        case "mermaid": comments = mermaidComment
        default: comments = slashComment
        }
        comments.enumerateMatches(in: s, range: range) { match, _, _ in
            guard let match else { return }
            let ink: NoteInk = match.range(at: 1).location == NSNotFound ? .mutedInk : .adaptive(0x14704B, 0x8BDEB7)
            t.addAttribute(.foregroundColor, value: ink, range: match.range)
        }
    }
}

struct EditorStyle {
    var size: CGFloat
    var live: Bool
    var body: NoteFont { live ? .systemFont(ofSize: size) : .monospacedSystemFont(ofSize: size - 2, weight: .regular) }
    var code: [NSAttributedString.Key: Any] {
        [.font: NoteFont.monospacedSystemFont(ofSize: size - 2, weight: .regular), .backgroundColor: NoteInk.subtle]
    }
    var typing: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = live ? 4 : 3
        p.lineBreakMode = .byWordWrapping
        p.defaultTabInterval = (size - 2) * 2.4
        p.tabStops = []
        return [.font: body, .foregroundColor: NoteInk.ink, .paragraphStyle: p]
    }
    private static let atx = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})(?=[ \t\r\n]|$)"#)

    func heading(_ level: Int, first: Bool) -> [NSAttributedString.Key: Any] {
        #if os(macOS)
            let scale: [CGFloat] = [2.03, 1.42, 1.2, 1.08, 1, 0.94]
        #else
            let scale: [CGFloat] = [1.85, 1.34, 1.16, 1.08, 1, 0.94]
        #endif
        let points = size * scale[min(5, max(0, level - 1))]
        let p = NSMutableParagraphStyle()
        p.paragraphSpacingBefore = first ? 0 : 5
        p.paragraphSpacing = 3
        return [
            .font: NoteFont.systemFont(ofSize: points, weight: level == 1 ? .bold : .semibold),
            .kern: level == 1 ? -0.85 : -0.28, .paragraphStyle: p,
        ]
    }

    static func headingLevel(in source: String, line: NSRange) -> Int? {
        // Three spaces, six hashes, and the character following them.
        let prefix = source.slice(NSRange(location: line.location, length: min(10, line.length)))
        return atx.firstMatch(in: prefix, range: NSRange(location: 0, length: prefix.units))?.range(at: 1).length
    }

    func styled(
        projection: Projection, model: Markdown, active: NSRange?, markdown: Bool,
        ext: String, fragment: NSRange? = nil
    ) -> NSMutableAttributedString {
        let visible = fragment.map(projection.visibleRange)
        let rendered = visible.map(projection.display.slice) ?? projection.display
        func local(_ full: NSRange) -> NSRange {
            guard let visible else { return full }
            let hit = NSIntersectionRange(visible, full)
            if hit.length == 0 { return NSRange(location: 0, length: 0) }
            return NSRange(location: hit.location - visible.location, length: hit.length)
        }
        let t = NSMutableAttributedString(string: rendered, attributes: typing)
        let all = NSRange(location: 0, length: t.length)
        guard markdown else {
            if ext != "txt" && ext != "log" { CodeInk.color(t, range: all, language: ext) }
            return t
        }
        // Blank paragraphs use the same font as body text. TextKit uses
        // the newline's font to size the caret during vertical navigation.
        let fmt = NoteFonts.shared
        for span in model.spans {
            if let fragment, span.start >= fragment.end || span.end <= fragment.location { continue }
            let range = local(projection.visibleRange(span.range)).clamped(to: all.length)
            if range.length == 0 { continue }
            let editing = !live || (active.map { NSIntersectionRange(span.range, $0).length > 0 } ?? false)
            func ink(_ color: NoteInk) { t.addAttribute(.foregroundColor, value: color, range: range) }
            func font(_ f: NoteFont) { t.addAttribute(.font, value: f, range: range) }
            func trait(_ traits: NoteTraits) {
                t.enumerateAttribute(.font, in: range) { value, r, _ in
                    t.addAttribute(
                        .font, value: fmt.convert((value as? NoteFont) ?? body, toHaveTrait: traits), range: r)
                }
            }
            switch span.kind {
            case "heading":
                if live {
                    let first = range.location + (visible?.location ?? 0) == 0
                    t.addAttributes(heading(Int(span.arg) ?? 1, first: first), range: range)
                } else {
                    ink(.zircon)
                    trait(.boldFontMask)
                }
            case "hide":
                if editing { ink(.secondaryLabelColor) }
            case "italic": trait(.italicFontMask)
            case "bold": trait(.boldFontMask)
            case "underline": t.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case "strike": t.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case "checked" where live:
                ink(.secondaryLabelColor)
                t.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case "task":
                if editing {
                    ink(.secondaryLabelColor)
                } else if range.length == 1 {
                    let marker = NSTextAttachment()
                    #if os(macOS)
                        marker.attachmentCell = TaskCheckbox(checked: span.arg == "1", font: body)
                    #else
                        let checked = span.arg == "1"
                        let symbol = checked ? "checkmark.square.fill" : "square"
                        marker.image = UIImage(
                            systemName: symbol,
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))?
                            .withTintColor(checked ? .zircon : .secondaryLabel, renderingMode: .alwaysOriginal)
                        marker.bounds = CGRect(x: 0, y: -3, width: size + 1, height: size + 1)
                        marker.accessibilityLabel = checked ? "Checked task" : "Unchecked task"
                    #endif
                    t.addAttribute(.attachment, value: marker, range: range)
                }
            case "bullet": ink(.zircon)
            case "mathResult" where live:
                ink(span.arg == "?" ? .systemRed : .zircon)
                #if os(macOS)
                    t.addAttribute(
                        .toolTip,
                        value: span.arg == "?" ? "Check the expression and its variables" : "Calculated result",
                        range: range)
                #endif
            case "mathMarker": ink(.secondaryLabelColor)
            case "rule" where !editing && range.length == 1:
                t.addAttribute(.attachment, value: HorizontalRule(font: body), range: range)
            case "blockID", "rule": ink(.tertiaryLabelColor)
            case "sub", "sup":
                if live && !editing {
                    font(.systemFont(ofSize: size * 0.75))
                    t.addAttribute(.baselineOffset, value: size * (span.kind == "sup" ? 0.37 : -0.21), range: range)
                } else {
                    ink(.zircon)
                }
            case "highlight":
                t.addAttribute(.backgroundColor, value: NoteInk.mark(span.arg), range: range)
            case "textColor" where live:
                ink(.named(span.arg))
            case "font" where live:
                // Preserve the heading scale and any emphasis inside the run.
                // Missing fonts leave the system face in place on this device.
                t.enumerateAttribute(.font, in: range) { value, r, _ in
                    let current = (value as? NoteFont) ?? body
                    let traits = fmt.traits(of: current).intersection([.boldFontMask, .italicFontMask])
                    guard
                        var replacement = NoteFont(name: span.arg, size: current.pointSize)
                            ?? fmt.font(withFamily: span.arg, traits: [], weight: 5, size: current.pointSize)
                    else { return }
                    if !traits.isEmpty { replacement = fmt.convert(replacement, toHaveTrait: traits) }
                    t.addAttribute(.font, value: replacement, range: r)
                }
            case "tag":
                ink(.systemTeal)
                #if os(macOS)
                    t.addAttribute(.toolTip, value: "Command-click to search this tag", range: range)
                #endif
            case "link":
                ink(.zircon)
                if !editing {
                    #if os(macOS)
                        t.addAttribute(.cursor, value: NSCursor.pointingHand, range: range)
                    #endif
                    #if os(macOS)
                        t.addAttribute(.toolTip, value: span.arg, range: range)
                    #endif
                    t.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                    t.addAttribute(.underlineColor, value: NoteInk.zircon.withAlphaComponent(0.32), range: range)
                }
            case "quote":
                ink(.mutedInk)
                if live {
                    let p = NSMutableParagraphStyle()
                    p.headIndent = 15
                    p.firstLineHeadIndent = 15
                    p.lineSpacing = 4
                    t.addAttribute(.paragraphStyle, value: p, range: range)
                    trait(.italicFontMask)
                }
            case "code", "codeblock":
                t.addAttributes(code, range: range)
                if span.kind == "codeblock" {
                    CodeInk.color(t, range: range, language: span.arg)
                } else {
                    ink(.adaptive(0xA63265, 0xF995C6))
                }
            default: break
            }
        }
        for change in projection.changes where change.visible.length > 0 {
            if change.kind == "fold" || change.kind == "task" {
                let range = local(change.visible)
                guard range.length > 0 else { continue }
                #if os(macOS)
                    t.addAttribute(.cursor, value: NSCursor.pointingHand, range: range)
                #endif
                if change.kind == "fold" {
                    t.addAttributes(
                        [.foregroundColor: NoteInk.zircon, .font: NoteFont.systemFont(ofSize: 13, weight: .medium)],
                        range: range)
                }
            }
        }
        for block in model.blocks where !live || active.map({ NSIntersectionRange($0, block.range).length > 0 }) == true
        {
            let visible = local(projection.visibleRange(block.range)).clamped(to: t.length)
            if visible.length == 0 { continue }
            if block.kind == "meta" || block.kind == "table" {
                t.addAttribute(
                    .font, value: NoteFont.monospacedSystemFont(ofSize: size - 2, weight: .regular), range: visible)
                if block.kind == "meta" { CodeInk.color(t, range: visible, language: "yaml") }
            }
        }
        return t
    }
}
