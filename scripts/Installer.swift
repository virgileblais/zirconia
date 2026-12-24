import AppKit

// Finder draws the two icons and labels. Its coordinates start at the top left.
let canvas = NSRect(x: 0, y: 0, width: 560, height: 308)

func draw(scale: Int) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(canvas.width) * scale, pixelsHigh: Int(canvas.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))

    let pale = NSColor(srgbRed: 0.913, green: 0.931, blue: 0.957, alpha: 1)
    let white = NSColor(srgbRed: 0.987, green: 0.991, blue: 1, alpha: 1)
    NSGradient(starting: pale, ending: white)!.draw(in: canvas, angle: 83)
    let silver = NSColor(srgbRed: 0.72, green: 0.78, blue: 0.89, alpha: 1)

    func facet(_ points: [(Int, Int)], _ color: NSColor) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: points[0].0, y: points[0].1))
        for (x, y) in points.dropFirst() { path.line(to: NSPoint(x: x, y: y)) }
        path.close()
        color.setFill()
        path.fill()
    }
    facet([(0, 0), (0, 94), (62, 52)], .white.withAlphaComponent(0.53))
    facet([(0, 0), (62, 52), (139, 0)], silver.withAlphaComponent(0.12))
    facet([(0, 94), (0, 213), (62, 52)], silver.withAlphaComponent(0.09))
    facet([(62, 52), (139, 0), (216, 0)], .white.withAlphaComponent(0.45))
    facet([(560, 308), (560, 222), (489, 260)], silver.withAlphaComponent(0.12))
    facet([(560, 308), (489, 260), (398, 308)], silver.withAlphaComponent(0.05))
    facet([(560, 222), (560, 153), (489, 260)], silver.withAlphaComponent(0.065))
    facet([(489, 260), (398, 308), (329, 308)], .white.withAlphaComponent(0.82))

    let arrow = NSBezierPath()
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.lineWidth = 4.6
    arrow.move(to: NSPoint(x: 254, y: 182))
    arrow.line(to: NSPoint(x: 306, y: 182))
    arrow.move(to: NSPoint(x: 292, y: 196))
    arrow.line(to: NSPoint(x: 306, y: 182))
    arrow.line(to: NSPoint(x: 292, y: 168))
    NSColor(srgbRed: 0.46, green: 0.51, blue: 0.59, alpha: 1).setStroke()
    arrow.stroke()

    let message = NSAttributedString(
        string: "Drag Zirconia to Applications",
        attributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.23, green: 0.26, blue: 0.32, alpha: 1),
        ])
    message.draw(at: NSPoint(x: ((canvas.width - message.size().width) / 2).rounded(), y: 51))
    bitmap.size = canvas.size
    return bitmap
}

let images = [draw(scale: 1), draw(scale: 2)]
let tiff = NSBitmapImageRep.tiffRepresentationOfImageReps(in: images, using: .lzw, factor: 1)!
try tiff.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
