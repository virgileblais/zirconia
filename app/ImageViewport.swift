import AppKit

/// A zoom of 1 is always a fit in the *current* viewport, including after
/// resizing the window, toggling the sidebar or moving a tab.
final class ImageViewport: NSScrollView {
    private final class CenteredClip: NSClipView {
        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            var result = super.constrainBoundsRect(proposedBounds)
            guard let documentView else { return result }
            let size = documentView.frame.size
            if size.width <= result.width { result.origin.x = (size.width - result.width) / 2 }
            if size.height <= result.height { result.origin.y = (size.height - result.height) / 2 }
            return result
        }
    }

    private final class Picture: NSImageView {
        private var dragStart: NSPoint?
        override func mouseDown(with event: NSEvent) {
            guard let viewport = enclosingScrollView as? ImageViewport else { return }
            window?.makeFirstResponder(viewport)
            dragStart = event.locationInWindow
            if event.clickCount == 2 { viewport.toggleZoom(at: event) }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start = dragStart, let viewport = enclosingScrollView as? ImageViewport else { return }
            let current = event.locationInWindow
            let origin = viewport.contentView.bounds.origin
            viewport.pan(to: NSPoint(x: origin.x + start.x - current.x, y: origin.y + start.y - current.y))
            dragStart = current
        }
        override func mouseUp(with event: NSEvent) { dragStart = nil }
    }

    private let picture = Picture()
    private let embedded: Bool
    private(set) var zoomFactor: CGFloat = 1
    private var lastSize = NSSize.zero

    init(image: NSImage, label: String, embedded: Bool) {
        self.embedded = embedded
        super.init(frame: .zero)
        contentView = CenteredClip(frame: .zero)
        drawsBackground = false
        contentView.drawsBackground = false
        automaticallyAdjustsContentInsets = false
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = true
        scrollerStyle = .overlay
        autohidesScrollers = true
        picture.image = image
        picture.animates = true
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignCenter
        picture.setAccessibilityLabel(label)
        picture.autoresizingMask = []
        documentView = picture
        setAccessibilityHelp("Pinch, use Command plus or minus, or hold Shift and scroll. Command zero fits the image.")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    static func fitted(_ media: NSSize, within viewport: NSSize) -> NSSize {
        guard media.width > 0, media.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let scale = min(viewport.width / media.width, viewport.height / media.height)
        return NSSize(width: media.width * scale, height: media.height * scale)
    }

    override func layout() {
        super.layout()
        if lastSize != contentSize { resize(around: nil) }
    }

    private func resize(around anchor: NSPoint?) {
        guard let media = picture.image?.size, contentSize.width > 0, contentSize.height > 0 else { return }
        let old = picture.frame.size
        let origin = contentView.bounds.origin
        let from = anchor ?? NSPoint(x: lastSize.width / 2, y: lastSize.height / 2)
        let to = anchor ?? NSPoint(x: contentSize.width / 2, y: contentSize.height / 2)
        let fit = Self.fitted(media, within: contentSize)
        let size = NSSize(width: fit.width * zoomFactor, height: fit.height * zoomFactor)
        lastSize = contentSize
        picture.setFrameSize(size)
        let x = old.width > 0 ? (origin.x + from.x) / old.width : 0.5
        let y = old.height > 0 ? (origin.y + from.y) / old.height : 0.5
        pan(to: NSPoint(x: x * size.width - to.x, y: y * size.height - to.y))
    }

    private func pan(to point: NSPoint) {
        let clip = contentView
        let requested = NSRect(origin: point, size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(requested).origin)
        reflectScrolledClipView(clip)
    }

    private func anchor(_ event: NSEvent) -> NSPoint {
        let point = contentView.convert(event.locationInWindow, from: nil)
        return NSPoint(x: point.x - contentView.bounds.minX, y: point.y - contentView.bounds.minY)
    }

    func setZoom(_ value: CGFloat, around point: NSPoint? = nil) {
        guard value.isFinite else { return }
        zoomFactor = min(32, max(0.05, value))
        resize(around: point)
    }
    func zoom(_ step: CGFloat) {
        setZoom(step == 0 ? 1 : zoomFactor * pow(1.25, step))
    }
    private func toggleZoom(at event: NSEvent) {
        setZoom(zoomFactor == 1 ? 2 : 1, around: anchor(event))
    }
    override func smartMagnify(with event: NSEvent) { toggleZoom(at: event) }
    override func magnify(with event: NSEvent) {
        window?.makeFirstResponder(self)
        setZoom(zoomFactor * (1 + event.magnification), around: anchor(event))
    }
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.shift) {
            // AppKit remaps a shifted mouse wheel to the horizontal axis.
            let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            let amount = delta * (event.hasPreciseScrollingDeltas ? 0.012 : 0.16)
            window?.makeFirstResponder(self)
            setZoom(zoomFactor * exp(amount), around: anchor(event))
        } else if embedded && (zoomFactor <= 1 || window?.firstResponder !== self) {
            superview?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
