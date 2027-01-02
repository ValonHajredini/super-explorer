import AppKit
import Observation
import SuperExplorerCore

/// The saved terminal setups (TM5) and what each of them is doing (TM6): one for the whole app, so every window's footer shows the same chips.
/// The rules (what a setup holds, names, fitting) are Core's `TerminalSetups`; this keeps the file `<settings>/terminal-setups.json`,
/// and watches the shells of the tabs that have a setup open.
///
/// **What a chip shows** is the strongest `TerminalActivity` of the shells of the tabs that are that setup (`ShellActivity`, Core):
/// working (a spinner), waiting for an answer (yellow), finished while nobody looked (green, until its tab is in front) or nothing.
/// This is NOT the question before closing a terminal (`TerminalSession.isBusy`): a program that rests at its own prompt still runs.
/// It is looked at when a shell says something changed (`.terminalActivityDidSettle`: a prompt or command line marked, a status
/// report, its output settled, it ended — never per byte), when another window or tab comes to the front, and by a once-a-second
/// timer that runs ONLY while some tab has a terminal. The same is kept per tab (`tabActivity`), saved setup or not: the tabs in the
/// title bar show it (`TabStripSeams.activity`).
@Observable
final class TerminalSetupsModel {
    static let shared = TerminalSetupsModel()

    private(set) var setups: TerminalSetups
    /// What each setup that is open in some tab is doing; a setup that does nothing has no entry.
    private(set) var activity: [String: TerminalActivity] = [:]
    /// What the program that waits in a setup is asking, in its own words.
    private(set) var notes: [String: String] = [:]
    /// What the terminals of each tab are doing, saved setup or not (the title bar's tabs show it); a tab that does nothing has no entry.
    private(set) var tabActivity: [ObjectIdentifier: TerminalActivity] = [:]
    @ObservationIgnored private var tabNotes: [ObjectIdentifier: String] = [:]
    /// The setups a shell is working in (the spinner).
    var busy: Set<String> { Set(activity.filter { $0.value == .working }.keys) }
    /// The last question a sheet asked (the test driver).
    @ObservationIgnored var lastQuestion: [String: Any] = [:]

    @ObservationIgnored private var strips = NSHashTable<TerminalSetupStripView>.weakObjects()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lookPending = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// What the open tabs ran at the last look (TM12).
    @ObservationIgnored private var lastPrograms: [[ShellProgram]] = []

    private init() {
        // a damaged file is no setups; a file of another version too (never half-read)
        var read = AppServices.shared.settings.get(TerminalSetups.namespace, as: TerminalSetups.self) ?? TerminalSetups()
        if read.version != TerminalSetups.currentVersion { read = TerminalSetups() }
        setups = read
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: .terminalActivityDidSettle, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.shellsChanged() }
            })
        // another tab or window is in front, or the app is: what finished in it has been seen
        for name in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.frontChanged() }
                })
        }
    }

    // MARK: changing

    /// Change the list and write it. Nothing is written when `body` says nothing changed.
    @discardableResult
    func change(_ body: (inout TerminalSetups) -> Bool) -> Bool {
        var next = setups
        guard body(&next) else { return false }
        setups = next
        do {
            try AppServices.shared.settings.set(TerminalSetups.namespace, next)
        } catch {
            FileHandle.standardError.write(Data("terminal setups: cannot write \(error)\n".utf8))
        }
        refresh()
        return true
    }

    // MARK: where a setup is open

    /// The tabs (of every window) that are this setup, the one in front most recently first.
    func tabs(of id: String) -> [BrowserWindowController] {
        let registry = AppServices.shared.windows
        return registry.controllers.filter { $0.context.model.state.activeTab.setupID == id }
            .sorted { registry.recency(of: [$0]) > registry.recency(of: [$1]) }
    }

    /// The first terminal pane's shells are what a tab "runs": every shell of every terminal pane of the tab.
    private func sessions(of controller: BrowserWindowController) -> [TerminalSession] {
        let model = controller.context.model
        return TerminalSession.all.values.filter { $0.model === model }
    }

    // MARK: activity

    /// The tab the user is looking at: the one showing in the window in front, while the app itself is in front. `nil` = none.
    private var tabInFront: BrowserWindowController? {
        guard NSApp.isActive, let focused = AppServices.shared.windows.focused, let window = focused.window, window.isVisible,
            !window.isMiniaturized
        else { return nil }
        return focused
    }

    /// What the terminals of this tab are doing, and what the program that waits there asks.
    func activity(ofTab controller: BrowserWindowController) -> (state: TerminalActivity, note: String) {
        let key = ObjectIdentifier(controller)
        return (tabActivity[key] ?? .idle, tabNotes[key] ?? "")
    }

    /// Look at every tab that has a terminal; start or stop the timer by whether any does.
    func refresh() {
        var open = false
        var next: [String: TerminalActivity] = [:]
        var asked: [String: String] = [:]
        var tabs: [ObjectIdentifier: TerminalActivity] = [:]
        var tabAsked: [ObjectIdentifier: String] = [:]
        let front = tabInFront
        for controller in AppServices.shared.windows.controllers {
            let seen = controller === front
            let sessions = sessions(of: controller)
            guard !sessions.isEmpty else { continue }
            open = true
            // every shell is looked at, in a tab that is a saved setup and in one that is not: its tab in the title bar says it too
            let states = sessions.map { ($0, $0.lookAtActivity(seen: seen)) }
            let waitingNote = states.first(where: { $0.1 == .waiting && !$0.0.activityNote.isEmpty })?.0.activityNote
            let whole = TerminalActivity.combined(states.map(\.1))
            if whole != .idle { tabs[ObjectIdentifier(controller)] = whole }
            if whole == .waiting, let waitingNote { tabAsked[ObjectIdentifier(controller)] = waitingNote }
            guard let id = setups.live(controller.context.model.state.activeTab.setupID) else { continue }
            let state = TerminalActivity.combined([next[id] ?? .idle] + states.map(\.1))
            if state != .idle { next[id] = state }
            if asked[id] == nil, let waitingNote { asked[id] = waitingNote }
        }
        asked = asked.filter { next[$0.key] == .waiting }
        if next != activity { activity = next }
        if asked != notes { notes = asked }
        if tabs != tabActivity || tabAsked != tabNotes {
            tabActivity = tabs
            tabNotes = tabAsked
            TabStrips.setNeedsReload()
        }
        if open, timer == nil {
            timer = Task { @MainActor [weak self] in
                var looks = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.refresh()
                    looks += 1
                    if looks % 5 == 0 { self?.rememberPrograms() }
                }
            }
        } else if !open {
            timer?.cancel()
            timer = nil
        }
    }

    /// Note what the shells run, so that a setup that is opened again — and every tab, in a session after a crash (TM13) — starts it again
    /// (TM12). Every five seconds while a terminal is open, and before a window closes or the app quits.
    func rememberPrograms() {
        var seen: [[ShellProgram]] = []
        for controller in AppServices.shared.windows.controllers {
            let tab = controller.context.model.activeTab
            guard tab.panes.contains(where: \.isTerminal) else { continue }
            let running = RunningPrograms.fill(tab.setupSnapshot, from: tab)
            seen.append(running.programs)
            guard let id = tab.setupID, let setup = setups.items.first(where: { $0.id == id }), !setup.differs(from: tab),
                tabs(of: id).first === controller
            else { continue }
            change { $0.remember(id: id, running: running, forgets: false) }
        }
        guard seen != lastPrograms else { return }
        lastPrograms = seen
        SessionRecorder.shared.scheduleSave()
    }

    /// A shell said something changed: look once, a moment later, whatever the number of shells that said it.
    private func shellsChanged() {
        guard !lookPending else { return }
        lookPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.lookPending = false
            self?.refresh()
        }
    }

    /// Another tab is in front: after the window has settled as the key one.
    private func frontChanged() {
        guard timer != nil else { return }
        Task { @MainActor [weak self] in self?.refresh() }
    }

    // MARK: the strips

    func stripAppeared(_ strip: TerminalSetupStripView) {
        strips.add(strip)
        refresh()
    }

    /// The strip of `controller`'s window (the test driver).
    func strip(of controller: BrowserWindowController?) -> TerminalSetupStripView? {
        guard let window = controller?.window else { return nil }
        return strips.allObjects.first { $0.window === window }
    }
}
