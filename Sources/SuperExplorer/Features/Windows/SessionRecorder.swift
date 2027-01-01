import AppKit
import SuperExplorerCore

/// Keeps `<userData>/settings/session.json` equal to what is on screen: every window (tab group) with its tabs, frame and
/// full-screen state, and every tab with its panes. Written (debounced) whenever something changes and, authoritatively,
/// when the app quits — so a quit, a crash and a force-quit all come back, and what a quit closes is never mistaken for
/// what the user closed.
final class SessionRecorder {
    static let shared = SessionRecorder()

    /// The settings namespace (the file is `session.json`).
    static let namespace = "session"
    /// A change is written this long after the last one: arrow-key selection, window dragging and tab drags come in bursts.
    static let debounce: Duration = .milliseconds(350)

    /// True while a saved session is being rebuilt: half-built state must never overwrite the file it came from.
    var isRestoring = false
    /// True from the moment the app decides to quit: windows closing then are not the user closing them.
    private(set) var isTerminating = false
    /// While a whole window is being closed tab by tab, the file is left alone (see `whilePaused`).
    private var pauseDepth = 0

    private var pending: Task<Void, Never>?
    private(set) var lastWrite: Date?
    private(set) var writeCount = 0

    private var settings: SettingsStore { AppServices.shared.settings }

    // MARK: reading

    /// The saved session; `nil` when there is none, it is unreadable or it comes from a newer version.
    func load() -> SessionSnapshot? {
        guard let snapshot: SessionSnapshot = settings.get(Self.namespace), !snapshot.restorableWindows.isEmpty else { return nil }
        return snapshot
    }

    // MARK: writing

    func scheduleSave() {
        guard !isRestoring, !isTerminating, pauseDepth == 0 else { return }
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Close a window (all of its tabs) without the half-closed states reaching the file. The session is written first, so if
    /// this was the last window the file still has it whole; afterwards, if other windows remain, it is written again.
    func whilePaused(_ body: () -> Void) {
        saveNow()
        pauseDepth += 1
        body()
        pauseDepth -= 1
        if !AppServices.shared.windows.controllers.isEmpty { scheduleSave() }
    }

    // MARK: closing
    //
    // Any tab but the app's last one: it is gone from the session (written a moment later). **The last one: the file keeps the
    // window it belonged to, whole** — a relaunch brings it back (Hap's E14.4). "Whole" is the hard part: the red close button of
    // a window with tabs closes every tab, and by the time a tab's `windowWillClose` runs AppKit has already taken it out of its
    // tab bar — the last one to close is alone, in a window of one. So the session is noted when a window is ASKED to close
    // (`windowShouldClose`: the tab bar is still whole), kept while that window's other tabs follow, and written if the closing
    // goes on until no window is left.

    /// The session as it was when the window that is closing was asked to, and that window's tabs.
    private var closing: (before: SessionSnapshot, tabs: Set<ObjectIdentifier>)?

    /// `controller`'s window is about to close (it is still in its tab bar). The first tab of a window to be asked notes the
    /// session; a tab of ANOTHER window starts over — the window closed before it was closed by the user and stays closed.
    func windowMayClose(_ controller: BrowserWindowController) {
        guard !isRestoring, !isTerminating, pauseDepth == 0 else { return }
        if closing?.tabs.contains(ObjectIdentifier(controller)) == true { return }
        TerminalSetupsModel.shared.rememberPrograms()
        closing = (currentSnapshot(), Set(AppServices.shared.windows.tabs(of: controller).map(ObjectIdentifier.init)))
    }

    /// `controller`'s window is closing (not the app quitting). Called before it leaves the registry.
    func windowIsClosing(_ controller: BrowserWindowController) {
        guard !isRestoring, !isTerminating, pauseDepth == 0 else { return }
        windowMayClose(controller)  // closed without being asked (`close()`): what is on screen now is all there is to note
        if AppServices.shared.windows.controllers.count <= 1, let whole = closing?.before {
            closing = nil
            write(whole)
        } else {
            scheduleSave()  // the write that follows forgets `closing`: the tabs of one window close well within one debounce
        }
    }

    /// Write the session now. Never an empty one: with no window open the file keeps what it had (the next launch restores
    /// the last window, and a fresh start opens the default one).
    func saveNow() {
        guard !isRestoring, !isTerminating else { return }
        pending?.cancel()
        pending = nil
        guard !AppServices.shared.windows.controllers.isEmpty else { return }
        let snapshot = currentSnapshot()
        if closing?.before != snapshot { closing = nil }  // something changed since a window was asked to close: that note is stale
        write(snapshot)
    }

    /// The file is replaced in one step (`SettingsStore.set` writes a temporary file and renames it): a crash or a power cut
    /// mid-write leaves the previous session, never half of one.
    private func write(_ snapshot: SessionSnapshot) {
        do {
            try settings.set(Self.namespace, snapshot)
            lastWrite = Date()
            writeCount += 1
        } catch {
            FileHandle.standardError.write(Data("session: cannot write \(error)\n".utf8))
        }
    }

    /// The last write before the app quits. Nothing after it may change the file (closing windows at exit is not the user's).
    func saveForTermination() {
        guard !isTerminating else { return }
        pauseDepth = 0
        TerminalSetupsModel.shared.rememberPrograms()
        saveNow()
        isTerminating = true
    }

    // MARK: the snapshot

    /// What is on screen now: windows back to front (the one the user was in last), each with its tabs in tab-bar order.
    func currentSnapshot() -> SessionSnapshot {
        let registry = AppServices.shared.windows
        let groups = registry.allTabGroups.filter { !$0.isEmpty }  // put-away windows (TM9) are open windows too
        // least recently in front first; windows never focused keep their creation order
        let backToFront = groups.enumerated().sorted { a, b in
            let (ra, rb) = (registry.recency(of: a.element), registry.recency(of: b.element))
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
        return SessionSnapshot(windows: backToFront.compactMap(snapshot(of:)))
    }

    private func snapshot(of group: [BrowserWindowController]) -> SessionWindow? {
        guard let first = group.first, let firstWindow = first.window else { return nil }
        // a window that is put away (TM9) has no tab group: its record knows which tab showed
        let shown = first.putAwayRecord?.selected ?? group.first { $0.window?.tabGroup?.selectedWindow === $0.window } ?? first
        let shownWindow = shown.window ?? firstWindow
        let isFullScreen = shownWindow.styleMask.contains(.fullScreen)
        let frame: NSRect
        if isFullScreen {
            frame = group.compactMap(\.frameBeforeFullScreen).first ?? shownWindow.frame
        } else {
            frame = shownWindow.frame
        }
        return SessionWindow(
            frame: SessionFrame(frame), isFullScreen: isFullScreen, selectedTab: group.firstIndex { $0 === shown } ?? 0,
            tabs: group.map { controller in
                let state = controller.context.model.state
                // only a saved setup starts its programs again (TM12)
                guard state.activeTab.setupID != nil else { return state.sessionTab }
                return RunningPrograms.fill(state.sessionTab, from: state.activeTab)
            })
    }
}
