// Draw the faceted mark at every requested size to avoid resampling small icons.
import AppKit

func color(_ rgb: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: a)
}

func paint(_ size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    let port = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = port
    let g = port.cgContext
    let unit = CGFloat(size) / 1024
    g.scaleBy(x: unit, y: unit)
    let tile = NSBezierPath(roundedRect: NSRect(x: 96, y: 98, width: 832, height: 832), xRadius: 206, yRadius: 206)
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -12 * unit), blur: unit * 23, color: color(0x191648, 0.38).cgColor)
    color(0x26264D).setFill()
    tile.fill()
    g.restoreGState()
    NSGradient(colors: [color(0x27258A),color(0x4842D4),color(0x8B80F7),color(0x82DCF9)])!.draw(in: tile, angle: 62)
    color(0xFFFFFF,0.46).setStroke()
    tile.lineWidth = 5
    tile.stroke()
    func facet(_ points: [NSPoint], _ a: Int, _ b: Int, _ angle: CGFloat = 72) {
        let polygon = NSBezierPath()
        polygon.move(to: points[0])
        for pt in points.dropFirst() { polygon.line(to: pt) }
        polygon.close()
        NSGradient(starting: color(a), ending: color(b))!.draw(in: polygon, angle: angle)
        color(0xFFFFFF,0.64).setStroke()
        polygon.lineWidth = 2
        polygon.stroke()
    }
    let top = NSPoint(x:512,y:829), bottom = NSPoint(x:512,y:193)
    let l = NSPoint(x:209,y:562), r = NSPoint(x:815,y:562)
    let a = NSPoint(x:345,y:742), b = NSPoint(x:679,y:742)
    let c = NSPoint(x:373,y:573), d = NSPoint(x:651,y:573)
    let m = NSPoint(x:512,y:669), n = NSPoint(x:512,y:466)
    facet([bottom,l,c],0xD7EFFF,0x72BAFF)
    facet([bottom,c,n],0xCEDEFF,0x5555D9)
    facet([bottom,n,d],0xF4FCFF,0x8C98F9)
    facet([bottom,d,r],0x85CFFF,0xD9F7FF,30)
    facet([l,c,a],0xF0FDFF,0xAAEBFF)
    facet([c,a,m],0x94D7FF,0xFFFFFF)
    facet([d,b,r],0x85CBF9,0xF3FFFF)
    facet([d,b,m],0xDBE7FF,0xAFDDFF)
    facet([top,a,m],0xFFFFFF,0xE0F9FF)
    facet([top,b,m],0xAFD9FF,0xF7FFFF)
    facet([m,c,n,d],0xBEE1FF,0xFFFFFF)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "build/Zirconia.iconset/icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try paint(size * scale).write(to: URL(fileURLWithPath: name))
    }
}
