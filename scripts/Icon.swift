import AppKit

// The small cut has broader flashes and a stronger rim for low pixel counts.
let full = NSImage(contentsOfFile: "Artwork/Zirconia.svg")!
let small = NSImage(contentsOfFile: "Artwork/Zirconia-Small.svg")!

func paint(_ size: Int) -> Data {
    let image = size <= 48 ? small : full
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "build/Zirconia.iconset/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try paint(size * scale).write(to: URL(fileURLWithPath: name))
    }
}
