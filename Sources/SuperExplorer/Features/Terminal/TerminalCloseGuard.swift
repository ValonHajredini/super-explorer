import AppKit
import SuperExplorerCore

/// "Close the terminal?" (TM2, Hap's E19.4): closing a pane, a smaller split, a tab or the app while a terminal is
/// running something asks first, in a sheet. **Closing a WINDOW does not ask any more (TM9): a window with a program running in one of its
/// terminals is put away instead, and the program keeps running** (`Features/WindowKeeper`). An idle terminal goes without a word, as does `exit`, and a logout or shutdown is
/// never held back. Every path that ends a terminal from outside comes through here.
final class TerminalCloseGuard {
    static let shared = TerminalCloseGuard()

    private struct Question {
        let alert: NSAlert
        let window: NSWindow
        let isQuit: Bool
    }

    /// The sheets that are up: one per window at the most (a sheet is modal for its window only).
    private var questions: [Question] = []
    /// Tabs whose closing was agreed to: their `windowShouldClose` lets them go.
    private var approved: Set<ObjectIdentifier> = []
    /// The click on a red close button that is being asked about: AppKit asks every tab of the window in turn, and each must stay.
    private var heldClick: (time: TimeInterval, tabs: Set<ObjectIdentifier>)?
    private var quitApproved = false
    private var poweringOff: ContinuousClock.Instant?

    private init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.poweringOff = .now }
        }
    }

    // MARK: what is running

    /// Every shell of the window's terminals — a split pane's too (TM3): busy = any one of them is busy.
    private func sessions(of model: BrowserModel) -> [TerminalSession] {
        TerminalSession.all.values.filter { $0.model === model }.sorted(by: Self.readingOrder)
    }

    /// Pane by pane, each pane's shells in reading order: the order the question lists them in.
    private static func readingOrder(_ a: TerminalSession, _ b: TerminalSession) -> Bool {
        if a.paneID.raw != b.paneID.raw { return a.paneID.raw < b.paneID.raw }
        let order = a.model?.pane(a.paneID)?.shells ?? []
        return (order.firstIndex(of: a.shellID) ?? 0) < (order.firstIndex(of: b.shellID) ?? 0)
    }

    private func busy(_ sessions: [TerminalSession]) -> [BusyTerminal] {
        let home = AppServices.shared.environment.home
        return sessions.compactMap { session in
            guard let command = session.runningCommand, let path = session.folder else { return nil }
            let folder =
                path == home ? String(localized: "your home folder") : FileManager.default.displayName(atPath: path.path)
            return BusyTerminal(command: command, folder: folder)
        }
    }

    // MARK: panes

    /// Do `proceed` now when none of these terminal panes is running anything — in ANY of its shells (TM3) — else after "Close". The
    /// question names every busy shell.
    func whenAllowed(ending panes: [PaneID], on window: NSWindow?, proceed: @escaping @MainActor () -> Void) {
        let ended = TerminalSession.all.values.filter { panes.contains($0.paneID) }.sorted(by: Self.readingOrder)
        ask(ifBusy: ended, on: window, proceed: proceed)
    }

    /// The same for single shells of a pane: closing one split asks about that shell only.
    func whenAllowed(endingShells shells: [TerminalShellID], in pane: PaneID, on window: NSWindow?, proceed: @escaping @MainActor () -> Void) {
        ask(ifBusy: shells.compactMap { TerminalSession.all[$0] }.filter { $0.paneID == pane }, on: window, proceed: proceed)
    }

    private func ask(ifBusy ended: [TerminalSession], on window: NSWindow?, proceed: @escaping @MainActor () -> Void) {
        let running = busy(ended)
        guard !running.isEmpty, let window else { return proceed() }
        guard window.attachedSheet == nil else { return }  // one question at a time
        ask(running, on: window) { proceed() }
    }

    private func isAsking(_ tabs: [BrowserWindowController]) -> Bool {
        questions.contains { question in tabs.contains { $0.window === question.window } }
    }

    // MARK: tabs and windows

    /// ⇧⌘W (and, through `windowShouldClose`, the red button and ⌘W on a window's only tab): with a program running in the foreground of
    /// ANY terminal of the window (TM9) the window is put away — ordered out, nothing ends, no question — else `close` it with every tab.
    func closeWindow(of controller: BrowserWindowController, close: @escaping @MainActor () -> Void) {
        let tabs = AppServices.shared.windows.tabs(of: controller)
        switch WindowKeeperRules.closeDecision(runningPrograms: WindowKeeper.runningPrograms(in: tabs)) {
        case .putAway: WindowKeeper.shared.putAway(controller)
        case .close: close()
        }
    }

    /// The window delegate's question (⌘W, a tab's ✕, the red button): false keeps the tab for now.
    ///
    /// **A WINDOW close** — the red button on a window of any number of tabs, ⌘W / the tab's ✕ on a window's ONLY tab, ⇧⌘W — with a
    /// program running in a terminal of any of its tabs puts the whole window away (TM9) and asks nothing. **A TAB close** — ⌘W or ✕ on
    /// one tab of several — still asks (TM2) when that tab runs something, and ends it on Close.
    func windowShouldClose(_ controller: BrowserWindowController) -> Bool {
        let id = ObjectIdentifier(controller)
        if approved.remove(id) != nil { return true }
        let event = NSApp.currentEvent
        if let heldClick, event?.timestamp == heldClick.time, heldClick.tabs.contains(id) { return false }

        let tabs = AppServices.shared.windows.tabs(of: controller)
        let redButton = event.map { Self.isCloseButton($0, of: tabs) } ?? false
        if tabs.count == 1 || redButton {
            guard WindowKeeperRules.closeDecision(runningPrograms: WindowKeeper.runningPrograms(in: tabs)) == .putAway else { return true }
            // AppKit asks every tab of the window in turn for the red button: each must stay
            if tabs.count > 1, let event { heldClick = (event.timestamp, Set(tabs.map(ObjectIdentifier.init))) }
            // the next turn: a tab bar must not change under its own click
            Task { WindowKeeper.shared.putAway(controller) }
            return false
        }

        let running = busy(sessions(of: controller.context.model))
        guard !running.isEmpty, let window = controller.window else { return true }
        guard !isAsking(tabs) else { return false }
        // a tab that does not show comes forward with its question (the next turn: a tab bar must not change under its own click)
        Task {
            WindowManager.show(controller)
            guard !isAsking(tabs) else { return }
            ask(running, on: window) {
                self.approved.insert(id)
                window.performClose(nil)
                self.approved.remove(id)
            }
        }
        return false
    }

    /// Is `event` a click on the close button of one of these windows — or an ⌥-click on any window's, which closes them all?
    private static func isCloseButton(_ event: NSEvent, of tabs: [BrowserWindowController]) -> Bool {
        guard event.type == .leftMouseUp || event.type == .leftMouseDown, let window = event.window,
            tabs.contains(where: { $0.window === window }) || event.modifierFlags.contains(.option), let button = window.standardWindowButton(.closeButton)
        else { return false }
        return button.convert(button.bounds, to: nil).contains(event.locationInWindow)
    }

    // MARK: quitting

    /// The quit Apple event of a logout, restart or shutdown says why (`kAEQuitReason`, 'why?'); ⌘Q and the Dock's Quit do not.
    private static var isSystemQuit: Bool {
        NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: 0x7768_793F) != nil
    }

    /// `applicationShouldTerminate`: true = quit. A second ⌘Q while the question is up answers it with yes: AppKit takes the
    /// sheet down before it asks (see `ask`), which leaves `quitApproved` here.
    func shouldTerminate() -> Bool {
        if quitApproved {
            quitApproved = false  // this quit only: should it not happen after all, the next one asks again
            return true
        }
        if !AppServices.shared.environment.confirmsQuit || Self.isSystemQuit { return true }
        if let poweringOff, poweringOff.duration(to: .now) < .seconds(120) { return true }
        let windows = AppServices.shared.windows
        let all = windows.controllers.flatMap { sessions(of: $0.context.model) }
        let running = busy(all)
        let busyModels = all.filter { $0.runningCommand != nil }.compactMap(\.model)
        // a window that was put away (TM9) is asked about too; the question shows on one that is on screen when there is one, else the
        // put-away window comes back for it (`WindowManager.show`) and stays on screen if the user says Cancel
        let holders = windows.controllers.filter { controller in busyModels.contains { $0 === controller.context.model } }
            .sorted { !$0.isPutAway && $1.isPutAway }
        guard !running.isEmpty, !holders.isEmpty else { return true }
        dismissAll()
        // a window with no sheet of its own, so the question shows at once
        let controller = holders.first { $0.window?.attachedSheet == nil } ?? holders[0]
        guard let window = controller.window else { return true }
        // quit from the Dock while the app is hidden or behind: the question has to be seen
        if !AppServices.shared.environment.isE2E {
            NSApp.unhide(nil)
            NSApp.activate()
        }
        WindowManager.show(controller)
        ask(running, on: window, isQuit: true) { [weak self] in
            self?.quitApproved = true
            // from the run loop, not from this task: `terminate` may wait there for tasks of its own (running transfers)
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        }
        return false
    }

    // MARK: the sheet

    private func ask(_ running: [BusyTerminal], on window: NSWindow, isQuit: Bool = false, close: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.messageText = CloseTerminalQuestion.title(running)
        alert.informativeText = CloseTerminalQuestion.message(running)
        // Close is the default, as Terminal's Terminate is; Esc is Cancel
        for (title, identifier) in [(String(localized: "Close"), "terminal.close.confirm"), (String(localized: "Cancel"), "terminal.close.cancel")] {
            let button = alert.addButton(withTitle: title)
            button.setAccessibilityIdentifier(identifier)
            button.cell?.setAccessibilityIdentifier(identifier)
        }
        quitApproved = false
        // AppKit would refuse to quit while a sheet is up: the second ⌘Q and a logout must reach `shouldTerminate`
        alert.window.preventsApplicationTerminationWhenModal = false
        questions.append(Question(alert: alert, window: window, isQuit: isQuit))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, let at = questions.firstIndex(where: { $0.alert === alert }) else { return }
            questions.remove(at: at)
            alert.window.orderOut(nil)  // the window can close only once its sheet is gone
            // `.abort` that is not ours (`dismissAll` forgets the question first) is AppKit's: the app was asked to quit again
            if response == .abort, isQuit { quitApproved = true }
            if response == .alertFirstButtonReturn { Task { close() } }
            // the user said Cancel to a quit: whoever asked for it (the updater's "Restart to Update", X19) hears that it is off
            else if isQuit, response != .abort { NotificationCenter.default.post(name: .quitWasCancelled, object: nil) }
        }
    }

    /// Take the questions down unanswered.
    private func dismissAll() {
        let open = questions
        questions = []
        for question in open {
            question.window.endSheet(question.alert.window, returnCode: .abort)
            question.alert.window.orderOut(nil)
        }
    }

    /// The test driver: the question asked last.
    var state: [String: Any] {
        guard let question = questions.last else { return [:] }
        return [
            "title": question.alert.messageText, "message": question.alert.informativeText,
            "buttons": question.alert.buttons.map(\.title), "quit": question.isQuit,
            "window": question.window.windowNumber,
        ]
    }
}

extension Notification.Name {
    /// The user answered a quit's question (a terminal that is busy) with Cancel: the app keeps running.
    static let quitWasCancelled = Notification.Name("SuperExplorer.quitWasCancelled")
    /// Some shell's busy / idle state may have changed (TM5's chips look again).
    static let terminalActivityDidSettle = Notification.Name("SuperExplorer.terminalActivityDidSettle")
}
