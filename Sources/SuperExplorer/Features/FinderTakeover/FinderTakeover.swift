import AppKit
import Observation
import SuperExplorerCore

/// **Desktop and Finder folders → Super Explorer (X8).** macOS lets no app be the default for folders and the Desktop belongs to
/// Finder, so when Finder opens a NEW window on a real folder (a double-click on the Desktop, a Dock folder, `open <folder>`, ⌘N)
/// this watcher asks Finder which folder it shows, closes the window and opens the folder here in a window of its own (as Finder does).
///
/// It watches only while Finder is the frontmost app (plus `TakeoverWatchRules.graceAfterLosingFront`): a double-click on the Desktop
/// activates Finder first. A tick (1/60 s) is a window-server look at Finder's on-screen window numbers and ⌥ — no Apple event; only
/// a number that was not there before asks Finder for its list. Every decision is `TakeoverPlanner`'s (Core).
@MainActor
@Observable
final class FinderTakeover {
    static let shared = FinderTakeover()

    var bridge: any FinderBridge = SystemFinderBridge()
    private(set) var planner = TakeoverPlanner()
    private(set) var isEnabled = false
    private(set) var access: FinderAccess = .undetermined
    private(set) var isWatching = false

    private var timer: Timer?
    /// The first list of a watch (the planner's baseline) while it is on its way; every later list waits for it.
    private var baselineTask: Task<Bool, Never>?
    private var activationObserver: NSObjectProtocol?
    private var lastFront = Date.distantPast
    private var listingInFlight = false
    private var relistRequested = false
    private var retryAt = Date.distantPast
    /// The on-screen numbers the list in flight was asked about.
    private var asking: Set<Int> = []
    /// Bumps on every switch off: a list that was in flight when the user unticked the box must do nothing when it lands.
    private var generation = 0

    // for the test driver
    private(set) var taken: [(id: Int, path: String)] = []
    private(set) var left: [(id: Int, reason: String)] = []
    private(set) var ticks = 0
    private(set) var watches = 0
    private(set) var activations = 0
    /// Folders that could not be opened here after Finder's window was closed and were handed back to Finder.
    private(set) var restoredToFinder = 0

    /// `SE_FINDER_TAKEOVER_TRACE=1` writes what the watch sees and decides to stderr, with a clock (a hand check of the real Finder).
    nonisolated static let tracing = ProcessInfo.processInfo.environment["SE_FINDER_TAKEOVER_TRACE"] == "1"
    nonisolated static func trace(_ text: @autoclosure () -> String) {
        guard tracing else { return }
        let clock = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)
        FileHandle.standardError.write(Data("[finder-takeover \(String(format: "%.3f", clock))] \(text())\n".utf8))
    }

    // MARK: on / off

    /// The checkbox. Switching on asks macOS for the Automation permission once (the system's question shows then); switching off
    /// stops everything at once and forgets what was seen.
    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        generation += 1
        if on {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated { if id == SystemFinderBridge.finderBundleID { self?.finderBecameFront() } }
            }
            askAccess()
            if bridge.isFinderFrontmost { finderBecameFront() } else { learnFinderWindows() }
        } else {
            if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
            activationObserver = nil
            stopWatching()
            planner = TakeoverPlanner()
            // a list that was in flight is ignored when it lands (`generation`), so it never clears this itself
            listingInFlight = false
            asking = []
            retryAt = .distantPast
        }
    }

    /// Ask (once per switch-on; the answer is also read again whenever the Settings window shows).
    func askAccess() {
        let generation = generation
        Task {
            let answer = await bridge.access(ask: true)
            Self.trace("access (asked): \(answer.rawValue)")
            if generation == self.generation { access = answer }
        }
    }

    /// Look without asking (the Settings window, when the user comes back from System Settings).
    func recheckAccess() {
        let generation = generation
        Task {
            let answer = await bridge.access(ask: false)
            if generation == self.generation, isEnabled { access = answer }
        }
    }

    /// Finder came to the front: the watch begins (or goes on). Every window that exists at this moment stays in Finder, whatever happens
    /// to it later (`TakeoverPlanner.begin`: only windows made after it can be taken).
    func finderBecameFront() {
        guard isEnabled else { return }
        lastFront = Date()
        guard !isWatching else { return }
        // The watermark must be one the window server really gave: a failed, empty or partial list would make every window look new
        // (watermark 0). Then nothing is watched at all, until Finder comes to the front again.
        guard let watermark = TakeoverPlanner.validWatermark(bridge.highestWindowNumber(), finderOnScreen: bridge.onScreenWindowNumbers()) else {
            Self.trace("no usable window number from the window server: nothing is taken in this watch")
            return
        }
        isWatching = true
        watches += 1
        planner.begin(watermark: watermark)
        baselineTask = nil
        Self.trace("watch begins, watermark \(planner.watermark ?? -1)")
        // the first list of the watch: it is the planner's baseline (windows hidden right now are never taken later), and it gets the
        // first Apple event of a session — slow, the connection and the script — over with before a window shows up
        Task { _ = await ensureBaseline() }
        let timer = Timer(timeInterval: TakeoverWatchRules.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.002   // a tolerance as big as the tick would let the system coalesce ticks and undo the 60 Hz
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// While no watch runs, Finder's windows — minimised ones and those on other Spaces too — are listed once, and all of them are old for
    /// every watch that follows (`TakeoverPlanner.floor`): a Finder window that was minimised after the last watch is newer than every
    /// other window of the system and would otherwise sit above the next watermark. A failed list changes nothing (the floor never falls).
    private func learnFinderWindows() {
        guard isEnabled else { return }
        let generation = generation
        Task {
            guard let windows = await bridge.listWindows(), generation == self.generation else { return }
            planner.raiseFloor(listed: windows)
            Self.trace("floor \(planner.floor)")
        }
    }

    /// Has the baseline list of this watch been taken? Asks for it if not (once at a time; a failed list is asked for again next time).
    private func ensureBaseline() async -> Bool {
        if planner.baselineApplied { return true }
        if baselineTask == nil {
            let generation = generation
            let watch = watches
            baselineTask = Task {
                let windows = await bridge.listWindows()
                guard generation == self.generation, watch == self.watches else { return false }
                baselineTask = nil
                guard let windows else { return false }
                planner.applyBaseline(windows, onScreen: bridge.onScreenWindowNumbers())
                Self.trace("baseline: Finder lists \(windows.map { "\($0.id)" }.joined(separator: ",")); known \(planner.decided.sorted())")
                return true
            }
        }
        return await baselineTask?.value ?? planner.baselineApplied
    }

    private func stopWatching() {
        let wasWatching = isWatching
        if wasWatching { Self.trace("watch ends") }
        baselineTask = nil
        timer?.invalidate()
        timer = nil
        isWatching = false
        relistRequested = false
        if wasWatching && isEnabled && !bridge.isFinderFrontmost { learnFinderWindows() }
    }

    // MARK: the watch

    private func tick() {
        ticks += 1
        let now = Date()
        planner.option.note(held: bridge.isOptionDown, at: now)
        if bridge.isFinderFrontmost {
            lastFront = now
        } else if now.timeIntervalSince(lastFront) > TakeoverWatchRules.graceAfterLosingFront {
            stopWatching()
            return
        }
        let onScreen = bridge.onScreenWindowNumbers()
        planner.observe(onScreen: onScreen)
        // a Finder that has only just started puts its old windows back, with new numbers: none of them is new
        // (and one whose start is unknown is treated the same: nothing is taken)
        guard let launched = bridge.finderLaunchDate, now.timeIntervalSince(launched) >= TakeoverWatchRules.finderSettle else {
            planner.markChecked(onScreen)
            return
        }
        // while a list is on its way, numbers it was asked about are covered
        let numbers = onScreen.subtracting(listingInFlight ? asking : [])
        guard planner.hasNewWindow(among: numbers) else { return }
        Self.trace("a new window number is on screen")
        requestList()
    }

    /// Finder is asked about each new window number by itself (`bridge.windowTarget`, ~5 ms) rather than for the whole list (~165 ms):
    /// the same rules decide (`planner.decide` — above the watermark, on screen now, past the baseline, not decided before), only
    /// the question is smaller. A window with no folder behind it stays in Finder; one Finder did not answer for is asked again in a
    /// second (nothing is taken meanwhile).
    private func requestList() {
        guard !listingInFlight else {
            relistRequested = true
            return
        }
        guard Date() >= retryAt else { return }
        listingInFlight = true
        relistRequested = false
        let generation = generation
        let asked = bridge.onScreenWindowNumbers()
        asking = asked
        let candidates = planner.newNumbers(among: asked)
        Task {
            // nothing is decided before the baseline list is in (it names the windows that were hidden when the watch began)
            let ready = await ensureBaseline()
            var answered = ready
            for id in ready ? candidates : [] {
                let answer = await bridge.windowTarget(id: id)
                guard generation == self.generation else { return }
                switch answer {
                case let answer?:
                    handle([FinderWindowInfo(id: id, path: answer.path)], onScreen: asked.union(bridge.onScreenWindowNumbers()))
                    planner.markChecked([id])
                case nil:
                    answered = false   // Finder did not answer: this one is asked about again
                }
            }
            guard generation == self.generation else { return }
            listingInFlight = false
            if answered {
                planner.markChecked(asked)
            } else {
                retryAt = Date().addingTimeInterval(1)   // Finder did not answer: take nothing, ask again in a second
            }
            if relistRequested, isWatching { requestList() }
        }
    }

    private func handle(_ windows: [FinderWindowInfo], onScreen: Set<Int>) {
        let now = Date()
        Self.trace("Finder shows \(windows.map { "\($0.id): \($0.path ?? "-")" }.joined(separator: ",")), on screen \(onScreen.sorted())")
        for decision in planner.decide(windows, onScreen: onScreen, now: now) {
            Self.trace("window \(decision.id): \(decision.verdict)")
            switch decision.verdict {
            case .take(let path):
                taken.append((decision.id, path))
                take(windowID: decision.id, path: path, now: now)
            case .leave(let reason):
                left.append((decision.id, reason.rawValue))
            }
        }
    }

    // MARK: the takeover

    /// Close Finder's window, open the folder here in a new window (or bring the window that already shows it forward) and bring Super Explorer forward. The close is sent FIRST (X9): it runs on
    /// the bridge's own queue, so it never waits for the open, and Finder fades the window out for ~0.3 s after it, which is the
    /// part of the flash nothing can shorten. The folder opens straight after, in the same main-thread turn: activation is only
    /// granted for a moment after the user's click.
    private func take(windowID: Int, path: String, now: Date) {
        Task { _ = await bridge.close(windowID: windowID) }
        let url = PathUtil.url(path)
        if planner.shouldOpen(path, now: now) { open(url) }
    }

    private func open(_ url: URL) {
        Self.trace("opening \(url.path)")
        // The window is being closed already (close-first, X9). A folder that cannot be opened here — it went away, or it is not readable
        // for this app — must not cost the user the window and give nothing back: Finder gets the folder again (when it exists, as an
        // expected window, so it is not taken once more; one that is really gone just fails to show).
        OpenFromOutside.shared.receive([url], inNewWindow: true) { [weak self] in
            Self.trace("could not open \(url.path) here: Finder shows it again")
            self?.restoredToFinder += 1
            AppServices.shared.opener.open(url)
        }
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: SystemFinderBridge.finderBundleID).first
        if FocusHandOver.bringForward(finder: finder) { activations += 1 }
    }

    // MARK: windows the app asks Finder for itself

    /// Super Explorer is about to ask Finder to show these items (Show in Finder, Reveal): the windows that come are not taken.
    func expectFinderWindows(revealing items: [URL]) {
        guard isEnabled else { return }
        planner.expected.expect(TakeoverPlanner.windowFolders(revealing: items.map(\.path)), now: Date())
    }

    /// …or to open these folders (a folder handed to the system opens in Finder): the window is on the folder itself.
    func expectFinderWindows(opening folders: [URL]) {
        guard isEnabled else { return }
        planner.expected.expect(folders.map(\.path), now: Date())
    }
}
