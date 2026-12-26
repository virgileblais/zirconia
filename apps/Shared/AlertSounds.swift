import Foundation

extension UserDefaults {
    static let muteInvalidActionsKey = "muteInvalidActions"

    var playAlertSounds: Bool {
        get { !bool(forKey: Self.muteInvalidActionsKey) }
        set { set(!newValue, forKey: Self.muteInvalidActionsKey) }
    }
}
