import AVFoundation
import AVKit
import AppKit
import SuperExplorerCore

/// A video in the viewer: the system's player (`AVPlayerView`, floating controls: play / pause, scrubbing, volume, Picture in Picture, Live
/// Text on a paused frame). **A video starts playing when it is shown** (as in Quick Look and on Windows) and stops when the viewer steps
/// away from it, closes, or the app hides (`MediaPlayback`'s events — the same ones the preview pane's players end with). The file is
/// read by `AVURLAsset` by ranges, never whole; `MediaProbe` (P6) reads its header first, so a video macOS cannot play (MKV, AVI, a codec it
/// lacks, DRM) is reported with P6's words instead of a black rectangle.
///
/// ← → Home End Esc are the viewer's, not the player's seek keys: the window takes them before the player sees them
/// (`ImageViewerWindow.sendEvent`); Space plays / pauses.
final class ImageViewerVideoViewController: NSViewController, ExternalMediaPlayer {
    private let player = AVPlayer()
    private let playerView = ViewerPlayerView()
    private var task: Task<Void, Never>?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var ended = false

    /// The video on show (nil = none).
    private(set) var url: URL?
    /// What is going on: `empty`, `probing`, `ready`, `unplayable`, `protected`.
    private(set) var phase = "empty"
    private(set) var facts: MediaFacts?
    /// This video cannot be played: the file and the plain words.
    var onUnavailable: ((URL, String) -> Void)?
    /// The video's facts are known / playback started or stopped.
    var onChange: (() -> Void)?
    var onKey: ((NSEvent) -> Bool)? {
        get { playerView.onKey }
        set { playerView.onKey = newValue }
    }

    /// Under the e2e driver nothing is ever heard (`MediaPlayback.silenced`): muted and volume zero, as the preview pane's players are.
    private var silenced: Bool { MediaPlayback.silenced }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    init() { super.init(nibName: nil, bundle: nil) }

    isolated deinit {
        task?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    override func loadView() {
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.showsFullScreenToggleButton = false  // the viewer has its own full screen
        playerView.showsSharingServiceButton = false  // X18 brings Share
        playerView.allowsPictureInPicturePlayback = true
        playerView.updatesNowPlayingInfoCenter = false
        playerView.allowsVideoFrameAnalysis = true  // Live Text on a paused frame
        playerView.videoGravity = .resizeAspect
        playerView.setAccessibilityIdentifier("imageviewer.player")
        view = playerView
        player.actionAtItemEnd = .pause
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) {
            [weak self] note in
            // the notification is the app's: the preview pane's players end too, and that is none of this player's business
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { if let self, let item, item === self.player.currentItem { self.ended = true } }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playbackChanged() }
        }
        MediaPlayback.external = self
    }

    // MARK: showing a video

    /// Show `url`: its header is read (bounded and cancellable), then it plays.
    func show(_ url: URL) {
        stop()
        self.url = url
        phase = "probing"
        playerView.setAccessibilityLabel(String(localized: "Video player for \(url.lastPathComponent)"))
        onChange?()
        task = Task { [weak self] in
            let probed = await MediaProbe.probe(url)
            guard !Task.isCancelled, let self, self.url == url, let probed else { return }
            apply(probed.facts, for: url)
        }
    }

    private func apply(_ facts: MediaFacts, for url: URL) {
        self.facts = facts
        guard facts.outcome == .playable else {
            phase = facts.outcome == .protected ? "protected" : "unplayable"
            onChange?()
            onUnavailable?(url, PreviewMediaRules.message(for: facts.outcome, kind: .video) ?? "")
            return
        }
        phase = "ready"
        ended = false
        player.replaceCurrentItem(with: AVPlayerItem(asset: MediaProbe.asset(url)))
        applyMute()
        MediaPlayback.pausePreviews()  // one player sounds at a time
        player.play()
        onChange?()
    }

    /// Stepped away, closed, emptied: nothing plays and nothing is held (the item, the file).
    func stop() {
        task?.cancel()
        task = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        url = nil
        facts = nil
        phase = "empty"
        ended = false
    }

    // MARK: playback

    var isPlaying: Bool { player.timeControlStatus != .paused }
    var window: NSWindow? { isViewLoaded ? view.window : nil }

    func pause() { player.pause() }

    /// The player's own trim bar can be shown (a playable local file; not while it is already up).
    var canTrim: Bool { phase == "ready" && playerView.canBeginTrimming }

    /// Show the system's trim bar; `completion` gets whether the user chose "Trim" (not Cancel).
    func beginTrimming(_ completion: @escaping @MainActor (Bool) -> Void) {
        guard canTrim else { return }
        player.pause()
        playerView.beginTrimming { result in
            MainActor.assumeIsolated { completion(result == .okButton) }
        }
    }

    /// The part the trim bar chose, in seconds. The bar writes it into the player item's playback end times.
    var trimRange: (start: Double, end: Double)? {
        guard let item = player.currentItem else { return nil }
        let total = item.duration.isNumeric ? item.duration.seconds : 0
        let start = item.reversePlaybackEndTime.isNumeric ? max(0, item.reversePlaybackEndTime.seconds) : 0
        let end = item.forwardPlaybackEndTime.isNumeric ? item.forwardPlaybackEndTime.seconds : total
        guard total > 0 else { return nil }
        return (start, min(end, total))
    }

    /// Take the trim bar's bounds off the player: the viewer keeps playing the whole clip, whatever was chosen for the copy.
    func resetTrimRange() {
        player.currentItem?.forwardPlaybackEndTime = .invalid
        player.currentItem?.reversePlaybackEndTime = .invalid
    }

    /// The video played to its end (and has not been restarted).
    var hasEnded: Bool { ended }

    /// Play on from where it was paused (the slideshow's resume).
    func resume() {
        guard phase == "ready", player.timeControlStatus == .paused else { return }
        applyMute()
        MediaPlayback.pausePreviews()
        player.play()
    }

    /// Play from the start.
    func restart() {
        guard phase == "ready" else { return }
        ended = false
        player.seek(to: .zero)
        applyMute()
        player.play()
    }

    /// Where the player is (the frame Copy takes).
    var currentTime: CMTime { player.currentTime() }

    /// Space: play / pause. At the end, play starts over.
    func togglePlayback() {
        guard phase == "ready" else { return }
        if player.timeControlStatus == .paused {
            if ended || atEnd { player.seek(to: .zero) }
            ended = false
            applyMute()
            MediaPlayback.pausePreviews()
            player.play()
        } else {
            player.pause()
        }
    }

    private var atEnd: Bool {
        guard let item = player.currentItem, item.duration.isNumeric, item.duration.seconds > 0 else { return false }
        return player.currentTime().seconds >= item.duration.seconds - 0.05
    }

    private func applyMute() {
        if silenced {
            player.isMuted = true
            player.volume = 0
        }
    }

    private func playbackChanged() { onChange?() }

    var testState: [String: Any] {
        var state: [String: Any] = [
            "phase": phase, "playing": isPlaying, "muted": player.isMuted, "volume": Double(player.volume), "ended": ended,
            "seconds": player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0,
        ]
        if let duration = facts?.duration { state["duration"] = duration }
        if let url { state["path"] = url.path }
        return state
    }
}

/// The player's view: keys the viewer owns never reach the player's own handling.
final class ViewerPlayerView: AVPlayerView {
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}
