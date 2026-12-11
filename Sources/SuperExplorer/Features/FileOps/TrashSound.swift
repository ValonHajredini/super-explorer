import AppKit

/// Finder's "move to Trash" sound, honouring System Settings ▸ Sound ▸ "Play user interface sound effects". Silent under e2e (a test must not
/// make noise); `played` counts the plays so a test can still assert it happened.
final class TrashSound {
    static let shared = TrashSound()
    private(set) var played = 0
    private var sound: NSSound?

    private static let url = URL(
        fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/move to trash.aif")

    private var interfaceSoundsEnabled: Bool {
        let value = UserDefaults(suiteName: "com.apple.systemsound")?.object(forKey: "com.apple.sound.uiaudio.enabled")
        return (value as? NSNumber)?.boolValue ?? true
    }

    func play() {
        played += 1
        if AppServices.shared.environment.isE2E || !interfaceSoundsEnabled { return }
        sound = NSSound(contentsOf: Self.url, byReference: true)
        sound?.play()
    }
}
