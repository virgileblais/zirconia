import AppKit

/// The only launch state before the user chooses a file or folder.
final class WelcomeView: Panel {
    private let logo = NSImageView()
    private let title = label("Zirconia", 35, .semibold, .ink)
    private let detail = label("Open a folder of notes or work on a single file.", 14, .regular, .mutedInk)
    let open = ActionButton("folder", title: " Open Folder…", tip: "Open Folder (⌘O)", size: 14, weight: .medium)
    private let file = ActionButton("doc", title: " Open File…", tip: "Open File (⇧⌘O)", size: 14, weight: .medium)

    init(openFolder: @escaping () -> Void, openFile: @escaping () -> Void) {
        super.init(frame: .zero)
        fill = .page
        logo.image = Bundle.main.url(forResource: "Zirconia", withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
        logo.imageScaling = .scaleProportionallyDown
        title.alignment = .center
        detail.alignment = .center
        open.run = openFolder
        file.run = openFile
        for button in [open, file] {
            button.bezelStyle = .glass
            button.isBordered = true
            button.controlSize = .large
        }
        open.keyEquivalent = "\r"
        add(logo, title, detail, open, file)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }
    override func layout() {
        super.layout()
        let x = bounds.midX
        let y = bounds.midY - 18
        logo.place(x - 66, y - 158, 132, 132)
        title.place(x - 200, y - 21, 400, 48)
        detail.place(x - 220, y + 32, 440, 22)
        open.place(x - 169, y + 83, 167, 42)
        file.place(x + 7, y + 83, 152, 42)
    }
}
