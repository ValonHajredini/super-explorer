import AppKit
import AudioToolbox

/// Finder's "move to Trash" sound, played the way the system plays its own interface sounds: an `AudioServices` system sound is a
/// *UI sound* (`kAudioServicesPropertyIsUISound`, on by default), so macOS itself keeps it silent when System Settings ▸ Sound ▸
/// "Play user interface sound effects" is off and plays it at the alert volume — no preference is read here (the key moved between
/// macOS versions). Silent under e2e (a test must not make noise); `played` counts the plays so a test can still assert it happened.
final class TrashSound {
    static let shared = TrashSound()
    private(set) var played = 0
    private var soundID: SystemSoundID?

    private static let url = URL(
        fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif")

    func play() {
        played += 1
        if AppServices.shared.environment.isE2E { return }
        if soundID == nil {
            var id: SystemSoundID = 0
            // a Mac without the file (a future macOS that moved it) just stays silent
            guard AudioServicesCreateSystemSoundID(Self.url as CFURL, &id) == kAudioServicesNoError else { return }
            soundID = id
        }
        if let soundID { AudioServicesPlaySystemSound(soundID) }
    }
}
