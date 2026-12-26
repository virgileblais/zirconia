import AppKit

extension UserDefaults {
    var confirmTrash: Bool {
        get { bool(forKey: "confirmTrash") }
        set { set(newValue, forKey: "confirmTrash") }
    }
    var playAlertSounds: Bool {
        get { !bool(forKey: "muteInvalidActions") }
        set { set(!newValue, forKey: "muteInvalidActions") }
    }
}

/// Unhandled keys reach the end of the AppKit responder chain here.
/// Keep the preference local to Zirconia, including in native text fields.
@objc(ZirconiaApplication) final class ZirconiaApplication: NSApplication {
    var preferences = UserDefaults.standard
    override func noResponder(for eventSelector: Selector) {
        if preferences.playAlertSounds { super.noResponder(for: eventSelector) }
    }
}

final class SettingsPanel: NSPanel {
    private let preferences: UserDefaults
    let confirmTrash = NSButton(checkboxWithTitle: "Ask before moving items to the Trash", target: nil, action: nil)
    let alertSounds = NSButton(checkboxWithTitle: "Play a sound for invalid actions", target: nil, action: nil)

    init(preferences: UserDefaults) {
        self.preferences = preferences
        super.init(
            contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        title = "Settings"
        isReleasedWhenClosed = false
        confirmTrash.state = preferences.confirmTrash ? .on : .off
        confirmTrash.target = self
        confirmTrash.action = #selector(toggleConfirmation)
        alertSounds.state = preferences.playAlertSounds ? .on : .off
        alertSounds.target = self
        alertSounds.action = #selector(toggleAlertSounds)
        let hint = NSTextField(wrappingLabelWithString: "This applies to files and folders in all Zirconia windows.")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [confirmTrash, hint, alertSounds])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(16, after: hint)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24)
        contentView = stack
        setContentSize(stack.fittingSize)
        center()
    }

    @objc private func toggleConfirmation() {
        preferences.confirmTrash = confirmTrash.state == .on
    }
    @objc private func toggleAlertSounds() {
        preferences.playAlertSounds = alertSounds.state == .on
    }
}
