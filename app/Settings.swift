import AppKit

extension UserDefaults {
    var confirmTrash: Bool {
        get { bool(forKey: "confirmTrash") }
        set { set(newValue, forKey: "confirmTrash") }
    }
}

final class SettingsPanel: NSPanel {
    private let preferences: UserDefaults
    let confirmTrash = NSButton(checkboxWithTitle: "Ask before moving items to the Trash", target: nil, action: nil)

    init(preferences: UserDefaults) {
        self.preferences = preferences
        super.init(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        title = "Settings"
        isReleasedWhenClosed = false
        confirmTrash.state = preferences.confirmTrash ? .on : .off
        confirmTrash.target = self
        confirmTrash.action = #selector(toggleConfirmation)
        let hint = NSTextField(wrappingLabelWithString: "This applies to files and folders in all Zirconia windows.")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [confirmTrash, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24)
        contentView = stack
        setContentSize(stack.fittingSize)
        center()
    }

    @objc private func toggleConfirmation() {
        preferences.confirmTrash = confirmTrash.state == .on
    }
}
