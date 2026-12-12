import AVFoundation
import AVKit
import AppKit
import SuperExplorerCore

/// The video / audio renderer of the preview pane. A video is an `AVPlayerView` (inline controls) fitted to the pane's width with
/// its poster frame on it until it plays; an audio file is a card (its cover, or a music note, and its title / artist / album)
/// over the same player's controls. **Nothing plays by itself**: playback starts when the user presses the player's play button,
/// clicks the picture, presses Space while the player has the keyboard, or runs View ▸ Play (⌘↩). Space with the keyboard in the file
/// list stays Quick Look's, as in Finder.
///
/// Playback ends when the selection moves on (this controller is replaced and goes), when the pane is put away
/// (`MediaRootView.viewDidHide`), when the view leaves its window, and — in `MediaPlayback` — when its window closes, the app
/// hides, or Quick Look opens. The file is read by `AVURLAsset` by ranges, never whole, so a movie of any size streams.
final class MediaPreviewViewController: NSViewController, PreviewRendering {
    private(set) var entry: FileEntry
    private let store = MediaFactsStore.shared
    private let preferences = MediaPreferences.shared

    private enum Phase: Equatable { case loading, ready, failed(MediaOutcome) }
    private enum Presentation { case none, video, audio }
    private var phase = Phase.loading
    private var presentation = Presentation.none
    private var facts: MediaFacts?
    /// What the extension and type said before the file was read (used for the words of a failure).
    private var guessedKind: PreviewMediaKind

    private let player = AVPlayer()
    private let playerView = AVPlayerView()
    private let posterView = PosterImageView()
    private var posterTask: Task<Void, Never>?
    private var posterPresent = false
    private var posterSize = CGSize.zero
    private var appliedKey: String?
    private var loop: ObservationLoop?
    private var preferenceLoop: ObservationLoop?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private let hover = HoverTracker()
    private var hovering = false
    private var mutedByHover = false
    private var ended = false
    /// This renderer asked the store for its file's probe and has not given the request back yet.
    private var probeRequested = false

    // views
    private let stage = StageView()
    private let spinner = NSProgressIndicator()
    private let message = PreviewMessage.label()
    private let footer = NSTextField(labelWithString: "")
    private let artworkView = NSImageView()
    private let artworkBackground = NSView()
    private let artworkFill = NSBox()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let artistLabel = NSTextField(wrappingLabelWithString: "")
    private let albumLabel = NSTextField(wrappingLabelWithString: "")
    private let textStack = NSStackView()
    private let audioColumn = NSStackView()
    private var layoutConstraints: [NSLayoutConstraint] = []
    private var hasArtwork = false

    init(entry: FileEntry) {
        self.entry = entry
        guessedKind = PreviewMediaKinds.kind(contentType: entry.contentTypeIdentifier, ext: entry.ext) ?? .video
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        posterTask?.cancel()
        loop?.cancel()
        preferenceLoop?.cancel()
        if probeRequested { store.cancel(entry) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: view

    override func loadView() {
        let root = MediaRootView()
        root.setAccessibilityIdentifier("preview.media")
        root.setAccessibilityElement(false)
        root.onHide = { [weak self] in self?.pause() }
        root.onLeaveWindow = { [weak self] in self?.pause() }
        view = root

        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.setContentHuggingPriority(.defaultLow, for: .vertical)
        stage.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        stage.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        footer.font = .preferredFont(forTextStyle: .caption1)
        footer.textColor = .secondaryLabelColor
        footer.alignment = .center
        footer.stringValue = String(localized: "Sound on hover")
        footer.setAccessibilityIdentifier("preview.media.hint")
        footer.isHidden = true

        let column = NSStackView(views: [stage, footer])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: root.topAnchor),
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stage.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: column.trailingAnchor),
        ])

        // the player: inline controls, no sharing / full-screen / picture-in-picture buttons (Open Full Size is Quick Look),
        // and it never takes over the Now Playing widget or runs Live Text on a frame
        playerView.player = player
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = false
        playerView.showsSharingServiceButton = false
        playerView.allowsPictureInPicturePlayback = false
        playerView.updatesNowPlayingInfoCenter = false
        playerView.allowsVideoFrameAnalysis = false
        playerView.videoGravity = .resizeAspect
        // rounded like the cover and the design's stage (the picture and the controls are clipped; nothing is drawn)
        playerView.wantsLayer = true
        playerView.layer?.cornerRadius = 10
        playerView.layer?.cornerCurve = .continuous
        playerView.layer?.masksToBounds = true
        playerView.setAccessibilityIdentifier("preview.media.player")
        playerView.setAccessibilityLabel(String(localized: "Player for \(entry.name)"))
        hover.onChange = { [weak self] inside in self?.setHovering(inside) }
        playerView.addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: hover, userInfo: nil))

        posterView.imageScaling = .scaleProportionallyUpOrDown
        posterView.imageAlignment = .alignCenter
        posterView.translatesAutoresizingMaskIntoConstraints = false
        posterView.setAccessibilityElement(false)
        posterView.isHidden = true
        if let overlay = playerView.contentOverlayView {
            overlay.addSubview(posterView)
            NSLayoutConstraint.activate([
                posterView.topAnchor.constraint(equalTo: overlay.topAnchor),
                posterView.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
                posterView.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
                posterView.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            ])
        }

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.setAccessibilityLabel(String(localized: "Loading"))
        stage.addSubview(spinner)

        // the pane's own "can't be shown" look (`PreviewMessage`): the same words in the same place in every renderer
        message.isHidden = true
        PreviewMessage.center(message, in: stage)

        buildAudioCard()

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
        ])

        player.actionAtItemEnd = .pause
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { if self?.atEnd == true { self?.ended = true } }
        }
        MediaPlayback.register(self)
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playbackChanged() }
        }
        applyMute()
        updateFooter()
        showLoading()
        store.load(entry)
        probeRequested = true
        loop = ObservationLoop { [weak self] in self?.refresh() }
        preferenceLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            _ = preferences.soundOnHover
            applyMute()
            updateFooter()
        }
    }

    /// The cover (or a note), then the title, artist and album: what an audio file is, above the player's controls.
    private func buildAudioCard() {
        // the plain fill behind a cover-less note (a stock box, so it follows the appearance); a real cover is drawn over it, rounded
        artworkFill.boxType = .custom
        artworkFill.borderWidth = 0
        artworkFill.cornerRadius = 10
        artworkFill.fillColor = .quaternarySystemFill
        artworkFill.translatesAutoresizingMaskIntoConstraints = false
        artworkFill.setAccessibilityElement(false)
        artworkBackground.translatesAutoresizingMaskIntoConstraints = false
        artworkBackground.setAccessibilityElement(false)
        artworkView.imageScaling = .scaleProportionallyUpOrDown
        artworkView.wantsLayer = true
        artworkView.layer?.cornerRadius = 10
        artworkView.layer?.cornerCurve = .continuous
        artworkView.layer?.masksToBounds = true
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        artworkView.setContentHuggingPriority(.init(1), for: .horizontal)
        artworkView.setContentHuggingPriority(.init(1), for: .vertical)
        artworkView.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        artworkView.setContentCompressionResistancePriority(.init(1), for: .vertical)
        artworkView.setAccessibilityIdentifier("preview.media.artwork")
        artworkBackground.addSubview(artworkFill)
        artworkBackground.addSubview(artworkView)
        var fixed = [
            artworkBackground.widthAnchor.constraint(equalToConstant: 128),
            artworkBackground.heightAnchor.constraint(equalToConstant: 128),
        ]
        for view in [artworkFill, artworkView] {
            fixed += [
                view.topAnchor.constraint(equalTo: artworkBackground.topAnchor), view.bottomAnchor.constraint(equalTo: artworkBackground.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: artworkBackground.leadingAnchor), view.trailingAnchor.constraint(equalTo: artworkBackground.trailingAnchor),
            ]
        }
        NSLayoutConstraint.activate(fixed)

        for (label, style, color, id) in [
            (titleLabel, NSFont.TextStyle.headline, NSColor.labelColor, "preview.media.title"),
            (artistLabel, .body, .labelColor, "preview.media.artist"),
            (albumLabel, .subheadline, .secondaryLabelColor, "preview.media.album"),
        ] {
            label.font = .preferredFont(forTextStyle: style)
            label.textColor = color
            label.alignment = .center
            label.maximumNumberOfLines = 2
            label.lineBreakMode = .byTruncatingTail
            label.isSelectable = true
            label.setAccessibilityIdentifier(id)
        }
        textStack.orientation = .vertical
        textStack.alignment = .centerX
        textStack.spacing = 2
        textStack.setViews([titleLabel, artistLabel, albumLabel], in: .top)
        textStack.translatesAutoresizingMaskIntoConstraints = false

        audioColumn.orientation = .vertical
        audioColumn.alignment = .centerX
        audioColumn.spacing = 14
        audioColumn.translatesAutoresizingMaskIntoConstraints = false
        audioColumn.isHidden = true
        audioColumn.setViews([artworkBackground, textStack], in: .top)
        stage.addSubview(audioColumn)
        NSLayoutConstraint.activate([
            audioColumn.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            audioColumn.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            audioColumn.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            audioColumn.topAnchor.constraint(greaterThanOrEqualTo: stage.topAnchor),
            audioColumn.bottomAnchor.constraint(lessThanOrEqualTo: stage.bottomAnchor),
            textStack.widthAnchor.constraint(equalTo: audioColumn.widthAnchor),
        ])
    }

    // MARK: following the probe

    /// Runs now and whenever the store (what it read) changes: show the file once it has been read.
    private func refresh() {
        guard isViewLoaded else { return }
        let key = "\(entry.url.path)|\(entry.modified?.timeIntervalSince1970 ?? 0)|\(entry.size ?? -1)"
        guard let probed = store.result(for: entry) else { return }
        guard key != appliedKey else { return }
        appliedKey = key
        apply(probed)
    }

    private func apply(_ probed: MediaProbe.Probed) {
        let facts = probed.facts
        self.facts = facts
        spinner.stopAnimation(nil)
        guard facts.outcome == .playable else {
            phase = .failed(facts.outcome)
            show(.none)
            message.stringValue = PreviewMediaRules.message(for: facts.outcome, kind: guessedKind) ?? ""
            message.isHidden = false
            return
        }
        phase = .ready
        message.isHidden = true
        ended = false
        player.replaceCurrentItem(with: AVPlayerItem(asset: MediaProbe.asset(entry.url)))
        if facts.hasVideo {
            show(.video)
            fitVideo(width: facts.width, height: facts.height)
            loadPoster(facts)
        } else {
            show(.audio)
            fillCard(facts, artwork: probed.artwork)
        }
        applyMute()
        updateFooter()
        playerView.setAccessibilityLabel(
            facts.hasVideo ? String(localized: "Video player for \(entry.name)") : String(localized: "Audio player for \(entry.name)"))
    }

    private func showLoading() {
        phase = .loading
        message.isHidden = true
        audioColumn.isHidden = true
        playerView.isHidden = true
        spinner.startAnimation(nil)
    }

    /// Put the player where the presentation wants it: alone in the stage (a video) or at the foot of the card (audio).
    private func show(_ new: Presentation) {
        NSLayoutConstraint.deactivate(layoutConstraints)
        layoutConstraints = []
        stage.fitted = nil
        presentation = new
        audioColumn.isHidden = new != .audio
        playerView.isHidden = new == .none
        playerView.removeFromSuperview()
        switch new {
        case .none: break
        case .video:
            playerView.translatesAutoresizingMaskIntoConstraints = true
            stage.addSubview(playerView)
        case .audio:
            playerView.translatesAutoresizingMaskIntoConstraints = false
            audioColumn.addArrangedSubview(playerView)
            layoutConstraints = [
                playerView.leadingAnchor.constraint(equalTo: audioColumn.leadingAnchor),
                playerView.trailingAnchor.constraint(equalTo: audioColumn.trailingAnchor),
                playerView.heightAnchor.constraint(equalToConstant: 52),
            ]
            NSLayoutConstraint.activate(layoutConstraints)
        }
    }

    /// The video as large as the pane allows, in its own shape; the pane is never resized for it. The stage places the player by
    /// frame (`StageView.layout`): AVKit's player view carries constraints of its own that Auto Layout would otherwise
    /// let widen the pane.
    private func fitVideo(width: Int?, height: Int?) {
        stage.aspect = (width ?? 0) > 0 && (height ?? 0) > 0 ? CGFloat(width!) / CGFloat(height!) : 16.0 / 9.0
        stage.fitted = playerView
        stage.needsLayout = true
    }

    private func loadPoster(_ facts: MediaFacts) {
        posterTask?.cancel()
        posterPresent = false
        posterView.image = nil
        posterView.isHidden = true
        let url = entry.url
        let time = PreviewMediaRules.posterTime(duration: facts.duration)
        let points = PreviewMediaRules.posterMaxPoints
        posterTask = Task { [weak self] in
            let frame = await MediaProbe.poster(of: url, at: time, maxPoints: points)
            guard !Task.isCancelled, let self, let frame else { return }
            let size = CGSize(width: frame.image.width, height: frame.image.height)
            posterView.image = NSImage(cgImage: frame.image, size: NSSize(width: size.width / 2, height: size.height / 2))
            posterSize = size
            posterPresent = true
            // a poster that arrives after the user pressed play has nothing to say
            posterView.isHidden = player.timeControlStatus != .paused || player.currentTime().seconds > 0.05
        }
    }

    private func fillCard(_ facts: MediaFacts, artwork: CGImage?) {
        titleLabel.stringValue = facts.title ?? ""
        artistLabel.stringValue = facts.artist ?? ""
        albumLabel.stringValue = facts.album ?? ""
        titleLabel.isHidden = facts.title == nil
        artistLabel.isHidden = facts.artist == nil
        albumLabel.isHidden = facts.album == nil
        textStack.isHidden = facts.title == nil && facts.artist == nil && facts.album == nil
        hasArtwork = artwork != nil
        if let artwork {
            let cover = NSImage(cgImage: artwork, size: NSSize(width: artwork.width, height: artwork.height))
            cover.accessibilityDescription = String(localized: "Cover art")
            artworkView.image = cover
            artworkView.imageScaling = .scaleProportionallyUpOrDown
            artworkView.contentTintColor = nil
            artworkFill.fillColor = .clear
        } else {
            // no cover: a music note on the system's quiet fill, like a file icon without a thumbnail
            let config = NSImage.SymbolConfiguration(pointSize: 52, weight: .light)
            artworkView.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: String(localized: "Audio file"))?.withSymbolConfiguration(config)
            artworkView.imageScaling = .scaleNone
            artworkView.contentTintColor = .secondaryLabelColor
            artworkFill.fillColor = .quaternarySystemFill
        }
        artworkView.setAccessibilityLabel(
            hasArtwork ? String(localized: "Cover art") : String(localized: "Audio file"))
    }

    // MARK: playback

    var isPlaying: Bool { player.timeControlStatus != .paused }

    /// Stop playing (the pane went away, the selection moved on, the window closed…). The position is kept.
    func pause() {
        player.pause()
    }

    /// Play / pause (View ▸ Play, ⌘↩, and what Space does while the player has the keyboard).
    func togglePlayback() {
        guard phase == .ready else { return }
        if player.timeControlStatus == .paused {
            if ended || atEnd { player.seek(to: .zero) }
            ended = false
            applyMute()
            player.play()
        } else {
            player.pause()
        }
    }

    var canTogglePlayback: Bool { phase == .ready }

    private var atEnd: Bool {
        guard let duration = player.currentItem?.duration, duration.isNumeric else { return false }
        return player.currentTime() >= duration
    }

    private func playbackChanged() {
        if player.timeControlStatus != .paused { MediaPlayback.pauseAll(but: self) }
        // the poster is the picture until the first frame plays, then the player's own picture takes over
        if player.timeControlStatus == .playing { posterView.isHidden = true }
    }

    // MARK: sound

    private func setHovering(_ inside: Bool) {
        hovering = inside
        applyMute()
    }

    /// For the driver: the pointer enters / leaves the player (a synthetic event does not reach a tracking area).
    func simulateHover(_ inside: Bool) { setHovering(inside) }

    /// "Sound on hover" off: the user's own volume and mute button decide and this never touches them. On: a video is silent until
    /// the pointer is over it. Under the e2e driver nothing is ever audible.
    private func applyMute() {
        if MediaPlayback.silenced {
            player.isMuted = true
            player.volume = 0
            return
        }
        let byHover = preferences.soundOnHover && presentation == .video
        if byHover {
            player.isMuted = PreviewMediaRules.isMuted(soundOnHover: true, hovering: hovering, silenced: false)
        } else if mutedByHover {
            player.isMuted = false  // the preference was turned off: the sound comes back
        }
        mutedByHover = byHover
    }

    /// Would the user hear it now? (the rule, apart from the test mode's silence)
    private var wantsSound: Bool {
        !PreviewMediaRules.isMuted(soundOnHover: preferences.soundOnHover && presentation == .video, hovering: hovering, silenced: false)
    }

    private func updateFooter() {
        footer.isHidden = !(preferences.soundOnHover && presentation == .video)
    }

    // MARK: PreviewRendering

    func update(entry new: FileEntry) -> Bool {
        guard new.url == entry.url else { return false }
        let changed = new.modified != entry.modified || new.size != entry.size
        guard changed, isViewLoaded else {
            entry = new
            return true
        }
        // the file changed on disk: read it again from the start
        pause()
        posterTask?.cancel()
        if probeRequested { store.cancel(entry) }
        entry = new
        appliedKey = nil
        facts = nil
        player.replaceCurrentItem(with: nil)
        show(.none)
        showLoading()
        store.load(entry)
        probeRequested = true
        refresh()
        return true
    }

    var testState: [String: Any] {
        guard isViewLoaded else { return ["phase": "loading"] }
        var result: [String: Any] = [
            "phase": phaseName,
            "presentation": presentation == .video ? "video" : presentation == .audio ? "audio" : "none",
            "playing": isPlaying,
            "currentTime": (player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0),
            "muted": player.isMuted,
            "volume": Double(player.volume),
            "wantsSound": wantsSound,
            "soundOnHover": preferences.soundOnHover,
            "hovering": hovering,
            "poster": posterPresent,
            "posterVisible": posterPresent && !posterView.isHidden,
            "ended": ended,
            "message": message.isHidden ? "" : message.stringValue,
            "hint": footer.isHidden ? "" : footer.stringValue,
            "player": ["width": Double(playerView.frame.width), "height": Double(playerView.frame.height), "hidden": playerView.isHidden],
            "stage": ["width": Double(stage.frame.width), "height": Double(stage.frame.height)],
            "controls": playerView.controlsStyle == .inline ? "inline" : "other",
            "hasArtwork": hasArtwork,
        ]
        if posterPresent { result["posterPixels"] = ["width": Double(posterSize.width), "height": Double(posterSize.height)] }
        if let facts {
            result["duration"] = facts.duration as Any? ?? NSNull()
            result["durationText"] = facts.duration.map(PreviewMediaFormat.duration) as Any? ?? NSNull()
            if let width = facts.width, let height = facts.height { result["dimensions"] = PreviewMediaFormat.dimensions(width: width, height: height) }
            result["codecs"] = facts.codecs
            result["title"] = facts.title as Any? ?? NSNull()
            result["artist"] = facts.artist as Any? ?? NSNull()
            result["album"] = facts.album as Any? ?? NSNull()
        }
        return result
    }

    private var phaseName: String {
        switch phase {
        case .loading: "loading"
        case .ready: "ready"
        case .failed(.protected): "protected"
        case .failed: "failed"
        }
    }
}

// MARK: pieces

/// The renderer's root: it tells its owner when it is put away (the preview pane collapsed hides it, or an ancestor), when its
/// window stops being the showing tab of its tab group, and when it leaves its window, so playback never goes on behind a pane
/// nobody can see.
final class MediaRootView: NSView {
    var onHide: (() -> Void)?
    var onLeaveWindow: (() -> Void)?
    private var tabObservation: NSKeyValueObservation?

    override func viewDidHide() {
        super.viewDidHide()
        onHide?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tabObservation = nil
        guard let window else {
            onLeaveWindow?()
            return
        }
        // Another tab of the window was chosen (or a new one opened in front): this one shows to nobody. Followed by KVO, as the
        // window controller follows it for the session — the window's occlusion state says the same only while the display is
        // awake, and a Mac whose screen is locked must not be the one place a hidden tab plays on.
        tabObservation = window.observe(\.tabGroup?.selectedWindow) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, let group = window.tabGroup else { return }
                if group.windows.count > 1, group.selectedWindow !== window { self.onHide?() }
            }
        }
    }
}

/// The area a video is shown in: the player is fitted into it by frame, in the video's own shape, as large as fits.
final class StageView: NSView {
    var aspect: CGFloat = 16.0 / 9.0
    weak var fitted: NSView?

    override func layout() {
        super.layout()
        guard let fitted, bounds.width > 0, bounds.height > 0 else { return }
        var width = bounds.width
        var height = width / aspect
        if height > bounds.height {
            height = bounds.height
            width = height * aspect
        }
        fitted.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(), width: width.rounded(), height: height.rounded())
    }
}

/// The poster frame: it lies on the video but never takes a click — the click is the player's (it plays and pauses).
final class PosterImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Reports the pointer entering and leaving the player.
final class HoverTracker: NSObject {
    var onChange: ((Bool) -> Void)?
    @objc(mouseEntered:) func mouseEntered(_ event: NSEvent) { onChange?(true) }
    @objc(mouseExited:) func mouseExited(_ event: NSEvent) { onChange?(false) }
}
