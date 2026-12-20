import AppKit
import Network
import Observation
import Synchronization
import SuperExplorerCore

/// NB9 (rule book §16): who can see this Mac. One choice per network, remembered; a network never seen starts as "Nobody" and asks once.
/// **The app writes the list** (`superdrop-visibility`); the login helper reads it and works out the network itself with the same Core code.
@MainActor
@Observable
final class SuperDropVisibilityCenter {
    static let shared = SuperDropVisibilityCenter()

    @ObservationIgnored nonisolated let store: SuperDropVisibilityStore
    /// The mode for the sessions' queues (the admitter asks it for every question): kept under a lock, written on the main thread.
    private nonisolated static let live = Mutex<SuperDropVisibility>(.nobody)
    nonisolated static var currentMode: SuperDropVisibility { live.withLock { $0 } }

    /// What this Mac shows of itself now.
    private(set) var mode = SuperDropVisibility.nobody
    /// The network was never seen: the map asks (§16.5).
    private(set) var isNew = false
    /// The network's fingerprint (never shown, never sent): `nil` = it cannot be told, which counts as new every time.
    private(set) var fingerprint: String?
    /// A person's answer for a network that cannot be fingerprinted: kept until the network changes (nothing to remember it by).
    @ObservationIgnored private var unlisted: SuperDropVisibility?
    /// How many times the network was read, and how many times it was found to be another one (test state).
    private(set) var reads = 0
    private(set) var networkChanges = 0
    private(set) var started = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var debounce: Task<Void, Never>?

    private init() {
        store = SuperDropVisibilityStore(settings: AppServices.shared.settings)
    }

    private var resolver: SuperDropVisibilityResolver { SuperDropVisibilityResolver(store: store, environment: AppServices.shared.environment) }

    /// Read the network and take the mode now (before the first announcement), then follow the network.
    func start() {
        guard !started else { return }
        started = true
        apply(resolver.resolve(), announce: false)
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.networkMayHaveChanged() } }
        monitor.start(queue: DispatchQueue(label: "app.superexplorer.superdrop.visibility.path"))
        self.monitor = monitor
        let wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkMayHaveChanged() }
        }
        observers = [wake]
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers = []
        debounce?.cancel()
        started = false
    }

    /// The path changed (or the Mac woke up): look at the network again in a moment — the system's record of it settles a little after the path does.
    func networkMayHaveChanged(delay: Duration = .milliseconds(800)) {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// Read the network now (e2e `superdrop.test.network`, and after a change of the path).
    func refresh() {
        let resolver = self.resolver
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { resolver.resolve() }.value
            self?.apply(result, announce: true)
        }
    }

    private func apply(_ result: (identity: SuperDropNetworkIdentity, state: SuperDropVisibilityState), announce: Bool) {
        reads += 1
        if result.identity.fingerprint != fingerprint || reads == 1 {
            if reads > 1 { networkChanges += 1 }
            unlisted = nil  // an answer for a network that could not be told belongs to that network only
        }
        fingerprint = result.identity.fingerprint
        var state = result.state
        if result.identity.fingerprint == nil, let unlisted { state = SuperDropVisibilityState(mode: unlisted, isNew: false) }
        // a network that is used is not forgotten
        if state.isNew == false, result.identity.fingerprint != nil { store.update { _ = $0.touch(result.identity.fingerprint, now: Date()) } }
        let changed = state.mode != mode || state.isNew != isNew
        mode = state.mode
        isNew = state.isNew
        Self.live.withLock { $0 = state.mode }
        if announce, changed { SuperDropService.shared.visibilityChanged() }
    }

    /// The person's choice for the network this Mac is on (the settings pop-up, the node's menu, the new-network line). Takes effect at once.
    func choose(_ new: SuperDropVisibility) {
        if let fingerprint {
            store.update { $0.set(new, for: fingerprint, now: Date()) }
        } else {
            unlisted = new
        }
        let changed = new != mode || isNew
        mode = new
        isNew = false
        Self.live.withLock { $0 = new }
        if changed { SuperDropService.shared.visibilityChanged() }
        DistributedNotificationCenter.default().postNotificationName(SuperDropHandOverSignal.trustChanged, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// The words under this Mac's node on the map (§16.1).
    var stateText: String { mode.stateText }

    var testState: [String: Any] {
        [
            "mode": mode.rawValue, "isNew": isNew, "fingerprintKnown": fingerprint != nil, "stateText": stateText, "reads": reads, "networkChanges": networkChanges,
            "networks": store.book().networks.count, "wire": mode.wire.map { $0 == .trustedOnly ? "trusted" : "everyone" } ?? "none",
        ]
    }
}
