import AudioToolbox
import Foundation

/// System Sound Services plays the short bundled cue without taking over
/// media playback or changing the audio session of the open note.
struct InvalidAction {
    private static let cue: SystemSoundID? = {
        guard let url = Bundle.main.url(forResource: "InvalidAction", withExtension: "wav") else { return nil }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr else { return nil }
        return id
    }()

    var preferences = UserDefaults.standard
    var play: (SystemSoundID) -> Void = AudioServicesPlaySystemSound

    func signal() {
        guard preferences.playAlertSounds, let id = Self.cue else { return }
        play(id)
    }
}
