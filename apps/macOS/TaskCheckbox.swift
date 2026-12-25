import AppKit
import ZirconiaCore

/// TextKit draws a single attachment per Markdown task. Cache the native
/// switch artwork so a long checklist never needs a view for every item.
final class TaskCheckbox: NSTextAttachmentCell {
    let checked: Bool
    private let side: CGFloat
    private let baseline: CGFloat

    init(checked: Bool, font: NSFont) {
        self.checked = checked
        side = min(24, max(12, font.pointSize.rounded(.down)))
        baseline = ((font.capHeight - side) / 2).rounded()
        super.init(textCell: "")
        setAccessibilityLabel(checked ? "Completed task" : "Incomplete task")
    }
    required init(coder: NSCoder) { fatalError() }

    override func cellSize() -> NSSize { NSSize(width: side, height: side) }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: baseline) }

    @MainActor private static var images = [NSAppearance.Name: [Bool: NSImage]]()

    @MainActor static func image(checked: Bool, appearance: NSAppearance) -> NSImage? {
        if let image = images[appearance.name]?[checked] { return image }
        let cell = NSButtonCell(textCell: "")
        cell.setButtonType(.switch)
        cell.imagePosition = .imageOnly
        cell.state = checked ? .on : .off
        let size = cell.cellSize
        let scale: CGFloat = 4
        // A grayscale destination retains the system shape, shadow and
        // checkmark, independent of the user's system accent color.
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 2, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.appearance = appearance
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        appearance.performAsCurrentDrawingAppearance { cell.draw(withFrame: view.bounds, in: view) }
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = size
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        images[appearance.name, default: [:]][checked] = image
        return image
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let appearance = controlView?.effectiveAppearance ?? NSAppearance.currentDrawing()
        Self.image(checked: checked, appearance: appearance)?.draw(
            in: cellFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
