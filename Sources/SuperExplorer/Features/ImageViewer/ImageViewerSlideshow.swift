import AppKit
import QuartzCore
import SuperExplorerCore

/// What the slideshow is doing (the window controller keeps one).
struct SlideshowState {
    var running = false
    var paused = false
    /// The slideshow put the window in full screen (and so takes it out again); false when it was in full screen already.
    var enteredFullScreen = false
    /// The inspector was open and is put away for the show (and comes back).
    var restoresInspector = false
    /// The toolbar was showing and is put away for the show (and comes back).
    var hidToolbar = false
    var interval: TimeInterval = Slideshow.interval
    /// How many times the clock moved the show on by itself.
    var advances = 0
    var waiting = ""
    var transition = Slideshow.Transition.none
    var clock: Task<Void, Never>?
}

/// **View ▸ Start Slideshow (⇧⌘F) — the sequence full screen on black (X18).** One item every 3 seconds (`Slideshow.interval`); a video
/// plays to its end first, then the show moves on; at the last item it starts over. ← → step by hand and the clock starts again for the
/// item that comes up, Space pauses and resumes (a playing video pauses with it), Esc ends it — and leaves full screen when the slideshow
/// was what entered it. With Reduce Motion on, an item replaces the one before it with no cross-fade.
extension ImageViewerWindowController {
    var isSlideshowRunning: Bool { slideshow.running }

    /// Whether Reduce Motion is on (the system's setting; a test can force it).
    var reducesMotion: Bool { forcedReduceMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func startSlideshow() {
        guard !slideshow.running, sequence != nil, let window else { return }
        slideshow.running = true
        slideshow.paused = false
        slideshow.advances = 0
        slideshow.interval = Slideshow.interval(overrideMilliseconds: services.environment.isE2E ? ProcessInfo.processInfo.environment["SE_SLIDESHOW_INTERVAL_MS"] : nil)
        slideshow.transition = Slideshow.transition(reduceMotion: reducesMotion)
        let wasFullScreen = window.styleMask.contains(.fullScreen)
        slideshow.enteredFullScreen = !wasFullScreen
        if !wasFullScreen { window.toggleFullScreen(nil) }
        // black and quiet: no inspector, no notice, no pointer in the way
        slideshow.restoresInspector = isInspectorShown
        if isInspectorShown { inspectorItem.isCollapsed = true }
        clearNotice()
        liveText.reset()
        content.edgesSuppressed = true
        slideshow.hidToolbar = window.toolbar?.isVisible ?? false
        if slideshow.hidToolbar { window.toolbar?.isVisible = false }
        NSCursor.setHiddenUntilMouseMoves(true)
        scheduleSlideshowClock()
        refreshChrome()
    }

    func endSlideshow() {
        guard slideshow.running else { return }
        slideshow.running = false
        slideshow.paused = false
        slideshow.clock?.cancel()
        slideshow.clock = nil
        slideshow.waiting = ""
        content.edgesSuppressed = false
        if slideshow.hidToolbar { window?.toolbar?.isVisible = true }
        slideshow.hidToolbar = false
        if slideshow.restoresInspector { inspectorItem.isCollapsed = false }
        slideshow.restoresInspector = false
        if slideshow.enteredFullScreen, let window, window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        slideshow.enteredFullScreen = false
        refreshChrome()
        analyzeShownPicture()  // Live Text is back for the picture the show stopped on
    }

    /// The window is closing: the show stops without touching a window that is going away.
    func endSlideshowForClose() {
        slideshow.running = false
        slideshow.clock?.cancel()
        slideshow.clock = nil
    }

    /// Space: pause or resume the show (and the video playing in it).
    func toggleSlideshowPause() {
        guard slideshow.running else { return }
        slideshow.paused.toggle()
        if slideshow.paused {
            slideshow.clock?.cancel()
            slideshow.clock = nil
            slideshow.waiting = "paused"
            content.video.pause()
        } else {
            if currentKind == .video, content.video.phase == "ready", !content.video.hasEnded { content.video.resume() }
            scheduleSlideshowClock()
        }
    }

    /// The clock for the item on show: an interval for a picture (or a video that cannot play), the video's end for one that plays.
    /// Every item shown while the show runs — by the clock or by hand — starts it again.
    func scheduleSlideshowClock() {
        slideshow.clock?.cancel()
        slideshow.clock = nil
        guard slideshow.running, !slideshow.paused, sequence != nil else { return }
        let shown = currentURL
        slideshow.clock = Task { [weak self] in
            guard let self else { return }
            var wait = Slideshow.Wait.interval(slideshow.interval)
            if currentKind == .video {
                // the player first finds out what the file is
                while !Task.isCancelled, content.video.phase == "probing" || content.video.phase == "empty" {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                wait = Slideshow.wait(isVideo: true, canPlay: content.video.phase == "ready", interval: slideshow.interval)
            }
            switch wait {
            case .interval(let seconds):
                slideshow.waiting = "interval"
                try? await Task.sleep(for: .seconds(seconds))
            case .videoEnd:
                slideshow.waiting = "video-end"
                var wasHidden = false
                while !Task.isCancelled, !content.video.hasEnded {
                    try? await Task.sleep(for: .milliseconds(100))
                    // the player was stopped by the app being hidden: it plays on when the app is back
                    if NSApp.isHidden {
                        wasHidden = true
                    } else if wasHidden {
                        wasHidden = false
                        if content.video.phase == "ready" { content.video.resume() }
                    }
                }
            }
            // a hidden app does not run its show
            while !Task.isCancelled, NSApp.isHidden { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled, slideshow.running, !slideshow.paused, currentURL == shown else { return }
            advanceSlideshow()
        }
    }

    private func advanceSlideshow() {
        guard let sequence else { return }
        guard let index = Slideshow.next(after: sequence.index, count: sequence.count) else {
            scheduleSlideshowClock()  // one item: it stays (a lone video plays again)
            if currentKind == .video { content.video.restart() }
            return
        }
        slideshow.advances += 1
        if slideshow.transition == .crossFade, let layer = content.view.layer ?? { content.view.wantsLayer = true; return content.view.layer }() {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Slideshow.fadeDuration
            layer.add(fade, forKey: "slideshow.fade")
        }
        pick(index)
        lastDelta = 1
    }

    /// What the test state says about the show.
    var slideshowTestState: [String: Any] {
        [
            "running": slideshow.running, "paused": slideshow.paused, "interval": slideshow.interval, "advances": slideshow.advances,
            "waiting": slideshow.waiting, "transition": slideshow.transition.rawValue, "reduceMotion": reducesMotion,
            "enteredFullScreen": slideshow.enteredFullScreen,
        ]
    }
}
