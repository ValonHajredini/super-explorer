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
    /// The networks the Mac is on, primary first (never shown, never sent, never in the test state outside e2e): a link that cannot be told counts as new every time.
    @ObservationIgnored private(set) var links: [SuperDropNetworkLink] = []
    /// A person's answer for networks that cannot be fingerprinted: kept until the networks change (nothing to remember them by).
    @ObservationIgnored private var unlisted: SuperDropVisibility?
    /// A router is there and its hardware address is not known yet (after waking up, after a lease): quiet, looked at again every couple of seconds, for at most 30 s.
    private(set) var isPending = false
    @ObservationIgnored private var pending = SuperDropPendingTracker()
    /// How many networks the Mac is on (the settings say the choice applies to all of them).
    var networkCount: Int { links.count }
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
        retryWhilePending()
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
        let unknown = unlisted
        let expired = pending.expired(now: Date())
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { resolver.resolve(unknownChoice: unknown, pendingExpired: expired) }.value
            self?.apply(result, announce: true)
            self?.retryWhilePending()
        }
    }

    /// A reading that is "not known yet" is read again soon (§16.5); it never asks, and after 30 s it counts as a network that cannot be told.
    private func retryWhilePending() {
        guard isPending else { return }
        networkMayHaveChanged(delay: .seconds(SuperDropPendingTracker.retrySeconds))
    }

    private func apply(_ result: (identity: SuperDropNetworkIdentity, state: SuperDropVisibilityState), announce: Bool) {
        reads += 1
        // a pending link has no fingerprint yet: it is the same network again once it has one, so it never counts as a change (a wake-up or a lease is not a new network)
        let told = Set(result.identity.links.filter { !$0.isPending }.map { $0.fingerprint ?? "-" })
        let before = Set(links.filter { !$0.isPending }.map { $0.fingerprint ?? "-" })
        if reads == 1 || told != before {
            if reads > 1 { networkChanges += 1 }
            unlisted = nil  // an answer for networks that could not be told belongs to those networks only
        }
        links = result.identity.links
        let state = result.state
        pending.note(pending: state.isPending, now: Date())
        isPending = state.isPending
        // a network that is used is not forgotten
        if !state.isNew, !state.isPending {
            let now = Date()
            store.update { book in for link in result.identity.links { _ = book.touch(link.fingerprint, now: now) } }
        }
        let changed = state.mode != mode || state.isNew != isNew
        mode = state.mode
        isNew = state.isNew
        Self.live.withLock { $0 = state.mode }
        if announce, changed { SuperDropService.shared.visibilityChanged() }
    }

    /// The person's choice for the network this Mac is on (the settings pop-up, the node's menu, the new-network line). Takes effect at once.
    /// **It applies to every network the Mac is on right now** (§16.5): the most restrictive one rules, so a choice for one of them alone would change nothing on screen.
    func choose(_ new: SuperDropVisibility) {
        let now = Date()
        let fingerprints = links.compactMap(\.fingerprint)
        if !fingerprints.isEmpty { store.update { book in for fingerprint in fingerprints { book.set(new, for: fingerprint, now: now) } } }
        if links.contains(where: { $0.fingerprint == nil && !$0.isPending }) { unlisted = new }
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
            "mode": mode.rawValue, "isNew": isNew, "fingerprintKnown": links.contains { $0.fingerprint != nil }, "networkCount": links.count, "pending": isPending, "stateText": stateText, "reads": reads, "networkChanges": networkChanges,
            "networks": store.book().networks.count, "wire": mode.wire.map { $0 == .trustedOnly ? "trusted" : "everyone" } ?? "none",
        ]
    }
}
