import AppKit
import SuperExplorerCore

/// One Super Explorer window: the tab strip in the title bar, the toolbar under it, then a split view (sidebar | content), with its own
/// `BrowserModel`. Every window is a full browser — panes, selection and view state are per window.
///
/// **A tab is a window controller.** Super Explorer uses the system's native window tabs (`NSWindow` tabbing): ⌘T makes
/// another controller and `addTabbedWindow`s it, so every tab has its own `BrowserModel` (history, selection, view, sort,
/// preview state). The tabs are drawn by `TabStripView` (TB1), not by the system's bar. See `Features/Windows/WindowManager` for opening tabs and windows.
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    /// Windows with this identifier can join each other's tab bar (and nothing else's).
    static let tabbingIdentifier = "app.superexplorer.browser"

    let context: WindowContext
    /// The tabs in the title bar (TB1); every window of a tab group has its own, listing the whole group.
    private(set) var tabStrip: TabStripView?
    private let toolbarController: ToolbarController
    private var chromeLoop: ObservationLoop?
    private var sessionLoop: ObservationLoop?
    private var tabGroupObservations: [NSKeyValueObservation] = []
    /// The frame this window's tab group had before it went full screen (set while it is full screen; `Features/Windows`).
    var frameBeforeFullScreen: NSRect?
    /// Between `willEnter/ExitFullScreen` and `didEnter/ExitFullScreen`: AppKit ignores another toggle meanwhile (the test driver
    /// reports it so a test waits for the end of the animation instead of sleeping).
    private(set) var isChangingFullScreen = false
    /// TM9: the window (every tab of it at once) is ordered out, not closed, because a program still runs in one of its terminals
    /// (`Features/WindowKeeper`). It is still an open window — in the registry and the session — but not on screen.
    var isPutAway: Bool { putAwayRecord != nil }
    /// What was put away together: AppKit dissolves a tab group whose windows are ordered out, so the tabs, the one that showed and the
    /// frame are kept here and the group is made again when the window comes back (`WindowKeeper`).
    var putAwayRecord: PutAwayRecord?

    convenience init(startPath: URL, services: AppServices = .shared) {
        self.init(model: BrowserModel(startPath: startPath), services: services)
    }

    init(model: BrowserModel, services: AppServices = .shared) {
        let context = WindowContext(model: model, registry: services.registry, services: services)
        self.context = context

        let window = BrowserWindow(  // answers Edit ▸ Undo / Redo (U1, `Features/Undo`)
            contentRect: NSRect(origin: .zero, size: Metrics.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.minSize = Metrics.windowMinSize
        window.isReleasedWhenClosed = false
        // native window tabs (N2): the system tab bar, ⇧⌘\ overview, Merge All Windows… — each tab is one of these windows. They
        // join one group by our own commands (⌘T…) and when the user's setting (System Settings ▸ Desktop & Dock ▸ "Prefer tabs when
        // opening documents") says so
        window.tabbingMode = .automatic
        window.tabbingIdentifier = BrowserWindowController.tabbingIdentifier
        // TB1: `.expanded` gives the title bar a row of its own above the toolbar; the tab strip takes it, in place of the title
        window.titleVisibility = .hidden
        window.toolbarStyle = .expanded
        // Windows come back from our own session file (Features/Windows): frame, full screen, tabs, folders, selection… So AppKit's
        // state restoration and frame autosave are off for every window — nothing is restored twice, and it works whatever
        // "Close windows when quitting an application" says (AppKit skips restoring then; Finder always reopens its windows)
        window.isRestorable = false
        window.setFrameAutosaveName("")
        window.collectionBehavior.insert(.fullScreenPrimary)  // the green button and View ▸ Enter Full Screen (⌃⌘F) go full screen, as in Finder

        let split = MainSplitViewController(context: context)
        window.contentViewController = split
        // a new window's default size, cut to the screen it opens on (a restored one gets its saved frame afterwards — N2)
        let size = WindowPlacement.newWindowSize(
            preferred: (Double(Metrics.windowSize.width), Double(Metrics.windowSize.height)),
            screen: (NSScreen.main ?? NSScreen.screens.first).map { SessionFrame($0.visibleFrame) },
            minSize: (Double(Metrics.windowMinSize.width), Double(Metrics.windowMinSize.height)))
        window.setContentSize(NSSize(width: size.width, height: size.height))

        toolbarController = ToolbarController(context: context)
        window.toolbar = toolbarController.toolbar

        super.init(window: window)
        context.controller = self
        window.delegate = self
        tabStrip = window.installTabStrip(for: self)
        window.center()
        window.setAccessibilityIdentifier("window")
        services.windows.add(self)
        installChromeLoop()
        installSessionLoop()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Title, proxy icon and toolbar state follow the active pane; one observation loop reads everything they depend on.
    private func installChromeLoop() {
        chromeLoop = ObservationLoop { [weak self] in
            guard let self, let window else { return }
            let pane = context.model.activePane
            let path = pane.path
            // the Super Drop map (NB1) is no folder: its title is its name and it has no proxy icon
            window.title = pane.isSuperDrop ? String(localized: "Super Drop") : FileManager.default.displayName(atPath: path.path)
            window.representedURL = pane.isSuperDrop ? nil : path
            updateTabToolTip()
            toolbarController.refresh()
            TabStrips.setNeedsReload()
        }
    }

    /// Every change to this tab's folders, history, selection, view or sort is a reason to write the session again — and so
    /// is a change of the tab bar (a tab dragged to another place, out into its own window, or merged back).
    private func installSessionLoop() {
        sessionLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            _ = context.model.state  // read: the loop re-runs on every change
            SessionRecorder.shared.scheduleSave()
        }
        guard let window else { return }
        tabGroupObservations = [
            // KVO calls back on the main thread
            window.observe(\.tabGroup?.windows) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.updateTabToolTip()  // this window just joined (or left) a tab bar
                    TabStrips.setNeedsReload()
                    SessionRecorder.shared.scheduleSave()
                }
            },
            window.observe(\.tabGroup?.selectedWindow) { _, _ in
                MainActor.assumeIsolated {
                    TabStrips.setNeedsReload()
                    SessionRecorder.shared.scheduleSave()
                }
            },
        ]
    }

    /// The full path as the tab's tooltip (the bar itself is the system's).
    func updateTabToolTip() {
        let pane = context.model.activePane
        window?.tab.toolTip = pane.isSuperDrop ? String(localized: "Super Drop") : pane.path.path
    }

    /// The "+" button of the tab bar (and anything else that sends `newWindowForTab:` down the responder chain): the same as ⌘T.
    override func newWindowForTab(_ sender: Any?) {
        WindowManager.newTab(from: context)
    }

    /// Show the window. Under e2e the app is never activated: the window is ordered front without taking focus.
    func present() {
        guard let window else { return }
        if AppServices.shared.environment.isE2E {
            window.orderFront(nil)
        } else {
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        }
        (window.contentViewController as? MainSplitViewController)?.focusActivePane()
        toolbarController.refresh()  // the toolbar's items exist now: give them their first enabled / selected state
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        // a put-away window (TM9) that something other than `WindowManager.show` ordered in — the Window menu lists ordered-out windows —
        // comes back whole: its tab group is made again and it is shown the usual way
        if isPutAway { Task { WindowManager.show(self) } }
        AppServices.shared.windows.markFocused(self)
        SessionRecorder.shared.scheduleSave()  // another tab / window is in front now
    }
    func windowDidBecomeMain(_ notification: Notification) { AppServices.shared.windows.markFocused(self) }

    func windowDidMove(_ notification: Notification) { SessionRecorder.shared.scheduleSave() }
    func windowDidResize(_ notification: Notification) { SessionRecorder.shared.scheduleSave() }
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        (sender.contentViewController as? MainSplitViewController)?.windowWillResize(toWidth: frameSize.width, from: sender.frame.width)
        return frameSize
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        isChangingFullScreen = true
        // every tab of this window goes full screen with it: remember the frame they all return to
        let frame = window?.frame
        for tab in AppServices.shared.windows.tabs(of: self) { tab.frameBeforeFullScreen = frame }
    }
    func windowDidEnterFullScreen(_ notification: Notification) {
        isChangingFullScreen = false
        SessionRecorder.shared.scheduleSave()
    }
    func windowWillExitFullScreen(_ notification: Notification) { isChangingFullScreen = true }
    func windowDidExitFullScreen(_ notification: Notification) {
        isChangingFullScreen = false
        for tab in AppServices.shared.windows.tabs(of: self) { tab.frameBeforeFullScreen = nil }
        SessionRecorder.shared.scheduleSave()
        WindowKeeper.shared.didExitFullScreen(self)  // TM9: a window being put away leaves full screen first
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        isChangingFullScreen = false
        for tab in AppServices.shared.windows.tabs(of: self) { tab.frameBeforeFullScreen = nil }
    }
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        isChangingFullScreen = false
        WindowKeeper.shared.didFailToExitFullScreen(self)  // TM9
    }

    /// The close button, ⌘W and ⇧⌘W ask first — while this window is still in its tab bar. The session notes what the window
    /// looks like now: if this turns out to be the app's last window, that is what comes back (`SessionRecorder.windowMayClose`).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard TerminalCloseGuard.shared.windowShouldClose(self) else { return false }  // a busy terminal asks first (TM2)
        SessionRecorder.shared.windowMayClose(self)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        chromeLoop?.cancel()
        sessionLoop?.cancel()
        tabGroupObservations.removeAll()
        // the app's last window: the file keeps it, with every tab it had (a relaunch brings it back); any other: gone from the session
        SessionRecorder.shared.windowIsClosing(self)
        putAwayRecord = nil  // TM9: a tab closed by code while its window is away leaves no tab ↔ record cycle behind
        AppServices.shared.windows.remove(self)
        TabStrips.setNeedsReload()
    }
}
