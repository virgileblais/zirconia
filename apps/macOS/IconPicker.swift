import AppKit
import ImageIO
import UniformTypeIdentifiers
import ZirconiaCore
import ZirconiaShared

extension FileIcon {
    // Store a bounded, self-contained thumbnail. Scrolling never opens the
    // selected file, even when it lives on a disconnected or cloud drive.
    static func thumbnail(from url: URL) throws -> Data {
        let error = AppError("Choose a readable SVG, PNG, or other supported image.")
        let side = 64
        if url.pathExtension.lowercased() != "svg",
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                let data = NSBitmapImageRep(cgImage: thumb).representation(using: .png, properties: [:])
            else { throw error }
            return data
        }
        guard let vector = NSImage(contentsOf: url), vector.isValid,
            vector.size.width > 0, vector.size.height > 0,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { throw error }
        let extent = CGFloat(side)
        let scale = extent / max(vector.size.width, vector.size.height)
        let w = vector.size.width * scale
        let h = vector.size.height * scale
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        vector.draw(in: NSRect(x: (extent - w) / 2, y: (extent - h) / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw error }
        return data
    }
}

/// The picker edits a display preference. It never writes extended attributes
/// or creates support files in the user's folder.
final class IconPicker: NSViewController, NSSearchFieldDelegate {
    private static let symbols = """
        doc.text folder bookmark star heart tag pin flag
        sparkles diamond hexagon circle triangle square seal bolt
        book.closed books.vertical newspaper text.book.closed doc.richtext note.text list.bullet checklist
        pencil ruler paintbrush paintpalette scissors paperclip highlighter lightbulb
        calendar clock hourglass timer alarm target scope chart.bar
        chart.pie tablecells function number percent dollarsign.circle creditcard banknote
        shippingbox tray archivebox briefcase bag cart gift key
        person person.2 person.3 house building.2 globe map mappin
        car bicycle airplane tram ferry location compass binoculars
        camera photo film video waveform headphones music.note mic
        laptopcomputer display iphone terminal chevron.left.forwardslash.chevron.right cpu network externaldrive
        link arrow.triangle.branch rectangle.3.group bubble.left.bubble.right envelope paperplane bell checkmark.circle
        exclamationmark.triangle questionmark.circle info.circle lock shield eye gearshape wrench.and.screwdriver
        sun.max moon cloud cloud.rain rainbow snowflake drop flame
        tree leaf mountain.2 fish bird hare pawprint tortoise
        atom testtube.2 flask microscope brain.head.profile graduationcap cross.case stethoscope
        cup.and.saucer fork.knife birthday.cake figure.walk figure.run dumbbell gamecontroller trophy
        """
        .split(whereSeparator: \.isWhitespace).map(String.init)
    private static let emoji = [
        "💎 crystal diamond", "✨ sparkle", "🌟 star", "🌙 moon", "☀️ sun", "🌈 rainbow", "🔥 fire", "💡 idea",
        "📚 books", "📝 note", "📒 notebook", "🖋️ pen", "📎 clip", "🗂️ files", "📌 pin", "🔖 bookmark",
        "✅ done", "🎯 goal", "🚀 rocket", "🛠️ tools", "📆 date", "⏰ time", "📊 chart", "💰 money",
        "🎨 art", "🎬 movies", "🎧 audio", "🎵 music", "📷 camera", "💻 computer", "📱 phone", "🎮 games",
        "🧠 brain", "🔬 science", "🧪 experiment", "🧬 dna", "🎓 school", "🛡️ shield", "🔑 key", "🗺️ map",
        "🌍 world", "🏠 home", "✈️ travel", "🚲 bike", "🌱 plant", "🍃 leaves", "🌸 flower", "🌊 wave",
        "❤️ love", "🍀 luck", "☕ coffee", "🍎 apple", "🦊 fox", "🐈 cat", "🐕 dog", "🐳 whale",
    ]
    private static let palette = [
        "crystal", "gray", "red", "orange", "yellow", "green", "teal", "blue", "purple", "pink",
    ]
    private let item: Entry
    private let pick: (FileIcon?) -> Void
    private var current: FileIcon
    private let preview = FileBadge()
    let search = NSSearchField()
    let well = NSColorWell()
    private let colors = label("Color", 12, .medium, .mutedInk)
    let category = NSSegmentedControl(labels: ["Symbols", "Emoji"], trackingMode: .selectOne, target: nil, action: nil)
    let reset = ActionButton(title: "Reset", tip: "Restore default icon and color", size: 12)
    private let scroll = NSScrollView()
    private let grid = Panel()
    private var swatches: [ActionButton] = []
    private(set) var choices: [(String, ActionButton)] = []
    var close: (() -> Void)?

    init(item: Entry, icon: FileIcon?, pick: @escaping (FileIcon?) -> Void) {
        self.item = item
        current = icon ?? .fallback(item)
        self.pick = pick
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = Panel(frame: NSRect(x: 0, y: 0, width: 344, height: 413))
        view = root
        let name = label(item.title, 14, .semibold, .ink)
        let done = ActionButton(title: "Done", tip: "Done", size: 12, weight: .medium)
        done.useBezel()
        done.run = { [weak self] in self?.close?() }
        preview.place(18, 15, 24, 24)
        name.place(51, 17, 196, 20)
        done.place(257, 11, 73, 31)
        category.selectedSegment = symbol(current.symbol) == nil ? 1 : 0
        category.target = self
        category.action = #selector(reload)
        category.place(16, 52, 180, 27)
        let image = ActionButton("photo", title: "Choose Image…", tip: "Choose an image for this icon", size: 12)
        image.useBezel()
        image.place(202, 50, 128, 31)
        image.run = { [weak self] in self?.openImage() }
        search.delegate = self
        search.placeholderString = "Find a symbol or paste an emoji"
        search.setAccessibilityLabel("Find an icon")
        search.place(16, 87, 312, 27)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        scroll.place(12, 122, 320, 195)
        let divider = Panel(fill: .separatorColor)
        divider.place(16, 326, 312, 1)
        colors.place(19, 338, 156, 18)
        reset.place(269, 334, 61, 25)
        reset.run = { [weak self] in
            guard let self else { return }
            self.current = .fallback(self.item)
            self.pick(nil)
            self.updateSelection()
        }
        root.add(preview, name, done, category, image, search, scroll, divider, colors, reset)
        for (index, name) in Self.palette.enumerated() {
            let swatch = ActionButton("circle.fill", tip: name.capitalized, size: 18, color: .named(name)) {
                [weak self] in
                self?.choose(color: name)
            }
            swatch.place(14 + 28 * CGFloat(index), 364, 27, 30)
            swatches.append(swatch)
            root.addSubview(swatch)
        }
        well.colorWellStyle = .minimal
        well.supportsAlpha = false
        well.target = self
        well.action = #selector(customColor)
        well.toolTip = "Custom color"
        well.setAccessibilityLabel("Custom color")
        well.place(303, 367, 23, 23)
        root.addSubview(well)
        reload()
    }

    @objc func reload() {
        let text = search.stringValue.trimmed.lowercased()
        let emoji = category.selectedSegment == 1
        var options = (emoji ? Self.emoji : Self.symbols).filter { text.isEmpty || $0.contains(text) }
        if !text.isEmpty,
            (symbol(text) != nil || (text.count == 1 && text.first?.isASCII == false)) && !options.contains(text)
        {
            options.insert(text, at: 0)
        }
        grid.dismissSubviews()
        choices.removeAll(keepingCapacity: true)
        let rows = (options.count + 7) / 8
        grid.place(0, 0, 316, CGFloat(max(5, rows) * 39))
        if options.isEmpty {
            let empty = label("No matching icons", 13, .regular, .mutedInk)
            empty.alignment = .center
            empty.place(0, 82, 316, 20)
            grid.addSubview(empty)
        }
        for description in options {
            let icon = String(description.prefix(while: { $0 != " " }))
            let picture = symbol(icon, 17)
            guard picture != nil || icon.count == 1 else { continue }
            let button = ActionButton(
                picture == nil ? "" : icon, title: picture == nil ? icon : "", tip: description, size: 17)
            button.run = { [weak self] in self?.choose(symbol: icon) }
            let index = choices.count
            button.place(4 + CGFloat(index % 8) * 39, 2 + CGFloat(index / 8) * 39, 35, 35)
            grid.addSubview(button)
            choices.append((icon, button))
        }
        scroll.contentView.scroll(to: .zero)
        updateSelection()
    }

    private func updateSelection() {
        let color = NSColor.named(current.color)
        preview.apply(current, size: 19)
        let custom = current.imagePNG != nil
        colors.stringValue = custom ? "Original image colors" : "Color"
        well.isEnabled = !custom
        well.color = color
        for (index, swatch) in swatches.enumerated() {
            swatch.isEnabled = !custom
            let active = !custom && Self.palette[index] == current.color
            swatch.image = symbol(active ? "circle.inset.filled" : "circle.fill", active ? 20 : 18)
            swatch.setAccessibilityValue(active ? 1 : 0)
        }
        for (icon, button) in choices {
            let active = !custom && icon == current.symbol
            button.contentTintColor = color
            button.resting = active ? color.withAlphaComponent(0.15) : nil
            button.setAccessibilityValue(active ? 1 : 0)
        }
    }
    private func openImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .svg]
        panel.prompt = "Use Icon"
        panel.message = "Choose an image for \(item.name)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try chooseImage(url) } catch { presentError(error) }
    }
    func chooseImage(_ url: URL) throws {
        current.imagePNG = try FileIcon.thumbnail(from: url)
        pick(current)
        updateSelection()
    }
    func choose(symbol: String? = nil, color: String? = nil) {
        if current.imagePNG != nil && symbol == nil { return }
        current = FileIcon(symbol: symbol ?? current.symbol, color: color ?? current.color)
        pick(current)
        updateSelection()
    }
    @objc private func customColor() {
        guard let color = well.color.usingColorSpace(.sRGB) else { return }
        let hex = [color.redComponent, color.greenComponent, color.blueComponent].map {
            String(format: "%02X", Int((max(0, min(1, $0)) * 255).rounded()))
        }.joined()
        choose(color: "#" + hex)
    }
    func controlTextDidChange(_ obj: Notification) { reload() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.insertNewline(_:)), let first = choices.first {
            choose(symbol: first.0)
            return true
        }
        if command == #selector(NSResponder.cancelOperation(_:)) && search.stringValue.isEmpty {
            close?()
            return true
        }
        return false
    }
}
