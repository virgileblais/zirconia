import AppKit

// Regenerate the catalog from the same artwork used by the Mac icon.
let artwork = NSImage(contentsOfFile: "Artwork/Zirconia.svg")!
func render(_ size: Int, background: Bool, to filename: String) throws {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (background ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let frame = CGRect(x: 0, y: 0, width: size, height: size)
    if background {
        NSGradient(starting: .white, ending: NSColor(srgbRed: 0.82, green: 0.87, blue: 0.96, alpha: 1))!.draw(
            in: frame, angle: -70)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(srgbRed: 0.12, green: 0.22, blue: 0.42, alpha: 0.3)
        shadow.shadowBlurRadius = 32
        shadow.shadowOffset = CGSize(width: 0, height: -16)
        shadow.set()
    }
    let margin: CGFloat = background ? 38 : 0
    artwork.draw(in: frame.insetBy(dx: margin, dy: margin))
    NSGraphicsContext.restoreGraphicsState()
    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    try image.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: "apps/iOS/Assets.xcassets/" + filename))
}
try render(1024, background: true, to: "AppIcon.appiconset/Zirconia.png")
try render(240, background: false, to: "Gem.imageset/Gem.png")
