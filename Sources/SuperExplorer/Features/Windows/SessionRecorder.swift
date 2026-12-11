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

    /// The last window is closing (not the app quitting): write the session as it is NOW, with that window still in it, so a
    /// relaunch brings it back. Called before the window leaves the registry.
    func windowIsClosing(isLast: Bool) {
        if isLast, pauseDepth == 0 { saveNow() } else { scheduleSave() }
    }

    /// Write the session now. Never an empty one: with no window open the file keeps what it had (the next launch restores
    /// the last window, and a fresh start opens the default one).
    func saveNow() {
        guard !isRestoring, !isTerminating else { return }
        pending?.cancel()
        pending = nil
        guard !AppServices.shared.windows.controllers.isEmpty else { return }
        let snapshot = currentSnapshot()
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
        saveNow()
        isTerminating = true
    }

    // MARK: the snapshot

    /// What is on screen now: windows back to front (the one the user was in last), each with its tabs in tab-bar order.
    func currentSnapshot() -> SessionSnapshot {
        let registry = AppServices.shared.windows
        let groups = registry.tabGroups.filter { !$0.isEmpty }
        // least recently in front first; windows never focused keep their creation order
        let backToFront = groups.enumerated().sorted { a, b in
            let (ra, rb) = (registry.recency(of: a.element), registry.recency(of: b.element))
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
        return SessionSnapshot(windows: backToFront.compactMap(snapshot(of:)))
    }

    private func snapshot(of group: [BrowserWindowController]) -> SessionWindow? {
        guard let first = group.first, let firstWindow = first.window else { return nil }
        let shown = group.first { $0.window?.tabGroup?.selectedWindow === $0.window } ?? first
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
            tabs: group.map { $0.context.model.state.sessionTab })
    }
}
