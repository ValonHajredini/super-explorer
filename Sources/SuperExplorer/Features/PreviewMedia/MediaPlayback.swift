import AVFoundation
import AppKit
import Observation
import QuickLookUI
import SuperExplorerCore

/// The user's choice about sound (View ▸ Sound on Hover), remembered in the `preview-media` settings. `@Observable`: every
/// player on screen follows it live, in every window.
@Observable
final class MediaPreferences {
    static let shared = MediaPreferences()

    private(set) var soundOnHover: Bool

    private init() {
        soundOnHover = AppServices.shared.settings.get(PreviewMediaSettings.namespace, fallback: PreviewMediaSettings()).soundOnHover
    }

    func setSoundOnHover(_ on: Bool) {
        guard on != soundOnHover else { return }
        soundOnHover = on
        try? AppServices.shared.settings.set(PreviewMediaSettings.namespace, PreviewMediaSettings(soundOnHover: on))
    }
}

/// A player that is not the preview pane's (X17's viewer): it takes part in "one player sounds at a time" and ends with the same events
/// (its window closing, the app hiding, the displays sleeping, Quick Look opening).
@MainActor
protocol ExternalMediaPlayer: AnyObject {
    var isPlaying: Bool { get }
    var window: NSWindow? { get }
    func pause()
}

/// Every media preview that is alive, and the events that must end their playback: a window closing or going away, the app
/// hiding, the Mac's displays going to sleep, Quick Look opening (it plays the same file with its own sound). The selection
/// changing, the pane being put away, another tab being chosen and the view leaving its window are told by the player's own view
/// (`MediaPreviewViewController`), because that is where they are known.
@MainActor
enum MediaPlayback {
    private struct Weak { weak var controller: MediaPreviewViewController? }
    private static var controllers: [Weak] = []
    private static var observing = false

    /// Under the e2e driver nothing is ever heard: the player is muted and its volume is zero. A test must not make a sound on the
    /// developer's Mac, and `muted` / `volume` stay what they are so the state still says what a user would hear.
    static var silenced: Bool { AppServices.shared.environment.isE2E }

    /// The viewer's player (at most one: the viewer is one window).
    static weak var external: (any ExternalMediaPlayer)?

    /// The viewer's player started: no preview pane sounds with it.
    static func pausePreviews() { for controller in live { controller.pause() } }

    static func register(_ controller: MediaPreviewViewController) {
        controllers.removeAll { $0.controller == nil || $0.controller === controller }
        controllers.append(Weak(controller: controller))
        startObserving()
    }

    static var live: [MediaPreviewViewController] { controllers.compactMap(\.controller) }
    static var playingCount: Int { live.filter(\.isPlaying).count }

    /// Pause every player (`window` nil) or those shown in `window`.
    static func pause(in window: NSWindow? = nil) {
        for controller in live where window == nil || controller.view.window === window { controller.pause() }
        if let external, window == nil || external.window === window { external.pause() }
    }

    /// One player sounds at a time (Hap's rule): the one that starts pauses every other window's.
    static func pauseAll(but current: MediaPreviewViewController) {
        for controller in live where controller !== current { controller.pause() }
        external?.pause()
    }

    private static let listener = Listener()

    private static func startObserving() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        center.addObserver(listener, selector: #selector(Listener.windowEnding(_:)), name: NSWindow.willCloseNotification, object: nil)
        center.addObserver(listener, selector: #selector(Listener.windowEnding(_:)), name: NSWindow.willMiniaturizeNotification, object: nil)
        center.addObserver(listener, selector: #selector(Listener.occlusionChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(listener, selector: #selector(Listener.everythingEnding(_:)), name: NSApplication.willHideNotification, object: nil)
        center.addObserver(listener, selector: #selector(Listener.everythingEnding(_:)), name: NSApplication.willTerminateNotification, object: nil)
        workspace.addObserver(listener, selector: #selector(Listener.everythingEnding(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(listener, selector: #selector(Listener.everythingEnding(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        // Quick Look plays the file itself (Space, ⌘Y, "Open Full Size"): two sounds of one clip is never what anyone wanted
        center.addObserver(listener, selector: #selector(Listener.windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    /// Notifications are posted on the main thread, which is where the controllers live.
    final class Listener: NSObject {
        @objc func windowEnding(_ note: Notification) { MediaPlayback.pause(in: note.object as? NSWindow) }
        @objc func occlusionChanged(_ note: Notification) {
            // a window ordered out is not in front of anyone (a window merely covered by another is: the user did not put it
            // away). A tab that stops being the showing one is told by the player's own view (`MediaRootView`), display or not.
            guard let window = note.object as? NSWindow else { return }
            if !window.isVisible { MediaPlayback.pause(in: window) }
        }
        @objc func everythingEnding(_ note: Notification) { MediaPlayback.pause() }
        @objc func windowBecameKey(_ note: Notification) { if note.object is QLPreviewPanel { MediaPlayback.pause() } }
    }
}
