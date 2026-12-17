import AppKit
import Observation
import SuperExplorerCore

/// The saved terminal setups (TM5) and which of them are busy: one for the whole app, so every window's footer shows the same chips.
/// The rules (what a setup holds, names, fitting) are Core's `TerminalSetups`; this keeps the file `<settings>/terminal-setups.json`,
/// and watches the shells of the tabs that have a setup open.
///
/// **Busy** is `TerminalSession.isBusy` — exactly what the question before closing a terminal asks (`TerminalCloseGuard`), not a second check.
/// It is looked at when a shell says something changed (`.terminalActivityDidSettle`: a prompt or command line marked, its output settled,
/// it ended — never per byte), and by a once-a-second timer that runs ONLY while some tab has a setup open.
@Observable
final class TerminalSetupsModel {
    static let shared = TerminalSetupsModel()

    private(set) var setups: TerminalSetups
    /// The setups with a busy shell in some tab that has them open.
    private(set) var busy: Set<String> = []
    /// The last question a sheet asked (the test driver).
    @ObservationIgnored var lastQuestion: [String: Any] = [:]

    @ObservationIgnored private var strips = NSHashTable<TerminalSetupStripView>.weakObjects()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var lookPending = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        // a damaged file is no setups; a file of another version too (never half-read)
        var read = AppServices.shared.settings.get(TerminalSetups.namespace, as: TerminalSetups.self) ?? TerminalSetups()
        if read.version != TerminalSetups.currentVersion { read = TerminalSetups() }
        setups = read
        observer = NotificationCenter.default.addObserver(forName: .terminalActivityDidSettle, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activity() }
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

    // MARK: busy

    /// Look at every tab that has a setup open; start or stop the timer by whether any does.
    func refresh() {
        var open = false
        var next = Set<String>()
        for controller in AppServices.shared.windows.controllers {
            guard let id = setups.live(controller.context.model.state.activeTab.setupID) else { continue }
            open = true
            if next.contains(id) { continue }
            if sessions(of: controller).contains(where: \.isBusy) { next.insert(id) }
        }
        if next != busy { busy = next }
        if open, timer == nil {
            timer = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.refresh()
                }
            }
        } else if !open {
            timer?.cancel()
            timer = nil
        }
    }

    /// A shell said something changed: look once, a moment later, whatever the number of shells that said it.
    private func activity() {
        guard timer != nil, !lookPending else { return }
        lookPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.lookPending = false
            self?.refresh()
        }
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
