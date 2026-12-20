import AppKit

class InlineContent: HoverPanel {
    var onSource: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onOpen: ((String) -> Void)?
    var onHeightChange: (() -> Void)?
    func preferredSize(width: CGFloat) -> NSSize { NSSize(width: width, height: 80) }
    func jump(_ anchor: NoteAnchor) {}
}
