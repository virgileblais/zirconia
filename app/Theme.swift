import AppKit

extension NSColor {
    static func hex(_ rgb: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
    static func adaptive(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { a in .hex(a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) }
    }
    // White glass needs a darker edge against paper. Use the edge color for
    // interactive text to keep links and carets legible in either appearance.
    static let zircon = NSColor.adaptive(0x324F64, 0xEFF9FF)
    static let page = NSColor.adaptive(0xFFFFFF, 0x191B1E)
    static let ink = NSColor.adaptive(0x202428, 0xEBEFF2)
    static let mutedInk = NSColor.adaptive(0x616973, 0xB5BDC6)
    static let subtle = NSColor.adaptive(0xF3F6F8, 0x272C30)
    static let hairline = NSColor.adaptive(0xE1E7EB, 0x383F46)
    static let azure = NSColor.adaptive(0x2673CB, 0x79BCFF)
    static let colors = ["yellow", "orange", "pink", "purple", "blue", "green"]
    static func named(_ name: String) -> NSColor {
        let value = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if value.count == 6, let rgb = Int(value, radix: 16) { return .hex(rgb) }
        switch value {
        case "purple", "violet": return .systemPurple
        case "crystal", "silver": return .zircon
        case "indigo": return .systemIndigo
        case "blue": return .azure
        case "teal", "cyan": return .systemTeal
        case "green": return .adaptive(0x168656, 0x68DCA2)
        case "orange", "amber": return .systemOrange
        case "red": return .systemRed
        case "pink", "rose": return .systemPink
        case "yellow": return .systemYellow
        case "gray", "grey": return .mutedInk
        default: return .zircon
        }
    }
    static func mark(_ name: String) -> NSColor {
        let color: NSColor
        switch name {
        case "green": color = .hex(0x46D991)
        case "blue": color = .hex(0x62B2FF)
        case "pink": color = .hex(0xFF88B9)
        case "purple": color = .hex(0xB798FF)
        case "orange": color = .hex(0xFFAB51)
        default: color = name.hasPrefix("#") ? .named(name) : .hex(0xFFDA32)
        }
        return color.withAlphaComponent(0.36)
    }
}

func symbol(_ name: String, _ size: CGFloat = 14, weight: NSFont.Weight = .regular) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
}

func label(
    _ text: String = "", _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular,
    _ color: NSColor = .labelColor
) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.lineBreakMode = .byTruncatingTail
    field.textColor = color
    field.usesSingleLineMode = true
    field.isSelectable = false
    field.maximumNumberOfLines = 1
    return field
}

func iconView(_ name: String, _ color: NSColor = .secondaryLabelColor, _ size: CGFloat = 14) -> NSImageView {
    let view = NSImageView()
    view.image = symbol(name, size)
    view.contentTintColor = color
    view.imageScaling = .scaleProportionallyDown
    return view
}

extension NSView {
    func add(_ views: NSView...) { for view in views { addSubview(view) } }
    func place(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        let rect = NSRect(
            x: x.rounded(), y: y.rounded(), width: max(0, width.rounded()), height: max(0, height.rounded()))
        if frame != rect { frame = rect }
    }
    func pin(to parent: NSView) {
        parent.addSubview(self)
        frame = parent.bounds
        autoresizingMask = [.width, .height]
    }
    func dismissSubviews() {
        for view in subviews { view.removeFromSuperview() }
    }
    var darkMode: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

class Panel: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var stroke: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard fill != nil || stroke != nil else { return }
        let rect = stroke == nil ? bounds : bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        if let fill {
            fill.setFill()
            path.fill()
        }
        if let stroke {
            stroke.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    convenience init(fill: NSColor?, radius: CGFloat = 0, stroke: NSColor? = nil) {
        self.init(frame: .zero)
        self.fill = fill
        self.radius = radius
        self.stroke = stroke
    }
}

class HoverPanel: Panel {
    private var tracking: NSTrackingArea?
    var hovered = false { didSet { hoverChanged() } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let next = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil)
        tracking = next
        addTrackingArea(next)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    func hoverChanged() { needsDisplay = true }
}

/// Specular rim on the clear glass. Keep the dispersion on the edge so text
/// always sits on a neutral surface, including with Reduce Transparency.
final class Crystal: Panel {
    var rimOnly = false
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        Self.paint(bounds, radius: radius, dark: darkMode, rimOnly: rimOnly)
    }
    static func paint(_ bounds: NSRect, radius: CGFloat, dark: Bool, rimOnly: Bool = false) {
        guard !bounds.isEmpty else { return }
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if !rimOnly {
            let top = NSColor.hex(dark ? 0x59636C : 0xFFFFFF, alpha: opaque ? 1 : 0.96)
            let bottom = NSColor.hex(dark ? 0x363D44 : 0xDEE8EE, alpha: opaque ? 1 : 0.91)
            NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: 80)
        }
        let edge: CGFloat = rimOnly ? 0.8 : 1.15
        path.append(
            NSBezierPath(
                roundedRect: bounds.insetBy(dx: edge, dy: edge), xRadius: radius - edge, yRadius: radius - edge))
        path.windingRule = .evenOdd
        let alpha: CGFloat = rimOnly ? 0.35 : 0.72
        let spectrum = [0x8195AE, 0x96E5FF, 0xFFFFFF, 0xFFCDB0, 0xFFFFFF, 0xAEBFCF, 0xFFFFFF, 0x85CEE4]
        NSGradient(colors: spectrum.map { NSColor.hex($0, alpha: alpha) })?.draw(in: path, angle: -18)
    }
}

final class Glass: NSGlassEffectView {
    let content = Panel()
    init(radius: CGFloat, tint: NSColor? = nil) {
        super.init(frame: .zero)
        cornerRadius = radius
        tintColor = tint
        style = .regular
        contentView = content
    }
    required init?(coder: NSCoder) { fatalError() }
    func addRim() {
        let rim = Crystal()
        rim.radius = cornerRadius
        rim.rimOnly = true
        rim.pin(to: content)
    }
}

class ActionButton: NSButton {
    private var tracking: NSTrackingArea?
    private var hovering = false
    var run: (() -> Void)?
    var resting: NSColor? { didSet { updateBackground() } }
    var hoverColor: NSColor = .labelColor.withAlphaComponent(0.075)
    init(
        _ name: String = "", title text: String = "", tip: String = "", size: CGFloat = 14,
        weight: NSFont.Weight = .regular, color: NSColor = .labelColor, action: (() -> Void)? = nil
    ) {
        super.init(frame: .zero)
        self.run = action
        title = text
        target = self
        self.action = #selector(performBlock)
        setButtonType(.momentaryChange)
        bezelStyle = .accessoryBarAction
        isBordered = false
        focusRingType = .none
        imagePosition = text.isEmpty ? .imageOnly : (name.isEmpty ? .noImage : .imageLeading)
        if !name.isEmpty { image = symbol(name, size, weight: weight) }
        font = .systemFont(ofSize: size, weight: weight)
        contentTintColor = color
        imageScaling = .scaleProportionallyDown
        lineBreakMode = .byTruncatingTail
        toolTip = tip.isEmpty ? nil : tip
        setAccessibilityLabel(tip.isEmpty ? text : tip)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
            owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateBackground()
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateBackground()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }
    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (hovering && isEnabled ? hoverColor : resting)?.cgColor
        }
    }
    @objc private func performBlock() { run?() }
}

final class MenuAction: NSMenuItem {
    private let handler: () -> Void
    init(
        _ title: String, icon: String? = nil, key: String = "", flags: NSEvent.ModifierFlags = [.command],
        checked: Bool = false, action: @escaping () -> Void
    ) {
        handler = action
        super.init(title: title, action: #selector(trigger), keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = flags
        if let icon { image = symbol(icon) }
        if checked { state = .on }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func trigger() { handler() }
}

extension NSMenu {
    @discardableResult
    func entry(
        _ title: String, _ icon: String? = nil, key: String = "", flags: NSEvent.ModifierFlags = .command,
        checked: Bool = false, action: @escaping () -> Void
    ) -> MenuAction {
        let item = MenuAction(title, icon: icon, key: key, flags: flags, checked: checked, action: action)
        addItem(item)
        return item
    }
    func separator() { addItem(.separator()) }
    func branch(_ title: String, _ icon: String? = nil) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let icon { item.image = symbol(icon) }
        let child = NSMenu(title: title)
        item.submenu = child
        addItem(item)
        return child
    }
    func show(below view: NSView) {
        popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 3 : -3), in: view)
    }
}

func alert(_ title: String, _ message: String = "", buttons: [String] = ["OK"]) -> Int {
    let box = NSAlert()
    box.messageText = title
    box.informativeText = message
    for name in buttons { box.addButton(withTitle: name) }
    return box.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
}

func presentError(_ error: Error) { _ = alert("Zirconia", error.localizedDescription) }

struct PromptField {
    let name: String
    let value: String
    let placeholder: String
    let choices: [String]
    init(_ name: String, _ value: String = "", hint: String = "", choices: [String] = []) {
        self.name = name
        self.value = value
        self.placeholder = hint
        self.choices = choices
    }
}

func prompt(
    _ title: String, message: String = "", fields: [PromptField],
    accept: String = "Apply"
) -> [String]? {
    let box = NSAlert()
    box.messageText = title
    box.informativeText = message
    box.addButton(withTitle: accept)
    box.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    let panel = Panel(frame: NSRect(x: 0, y: 0, width: 380, height: 36 * fields.count + 4))
    var controls = [NSControl]()
    for (i, spec) in fields.enumerated() {
        let caption = label(spec.name, 12, .medium, .secondaryLabelColor)
        let y = CGFloat(i * 36) + 4
        caption.place(0, y + 4, 95, 20)
        let control: NSControl
        if spec.choices.isEmpty {
            let field = NSTextField(string: spec.value)
            field.placeholderString = spec.placeholder
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.cell?.isScrollable = true
            control = field
        } else {
            let popup = NSPopUpButton()
            popup.addItems(withTitles: spec.choices)
            popup.selectItem(withTitle: spec.value)
            control = popup
        }
        control.setAccessibilityLabel(spec.name)
        control.place(98, y, 278, 26)
        panel.add(caption, control)
        controls.last?.nextKeyView = control
        controls.append(control)
    }
    box.accessoryView = panel
    box.window.initialFirstResponder = controls.first
    guard box.runModal() == .alertFirstButtonReturn else { return nil }
    return controls.map { ($0 as? NSPopUpButton)?.titleOfSelectedItem ?? $0.stringValue }
}

func copyString(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
