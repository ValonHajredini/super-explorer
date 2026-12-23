import AppKit
import CryptoKit
import Network
import Observation
import SuperExplorerCore

/// Super Drop's one service per app (NB1): this computer's identity, the announcement, the search and the computers found.
/// It starts the first time the map is opened (that is the moment the system may ask for Local Network access — never for a user
/// who does not use Super Drop) and at every launch after that (`SuperDropSettings.used`).
@MainActor
@Observable
final class SuperDropService {
    static let shared = SuperDropService()

    struct Me: Equatable {
        var id: SuperDropID
        var name: String
        var os: SuperDropOS
        var model: String?
        /// NB10 (§17.6): the colour name the person chose for this Mac (one of the eight hue names), `nil` = the one the ID gives.
        var colour: String?
    }

    private(set) var me: Me?
    private(set) var peers: [SuperDropPeer] = []
    private(set) var advertising = false
    private(set) var browsing = false
    private(set) var started = false
    /// How many times this run started the service (NB11: stays 0 for a person who never opened Super Drop, whatever menus they build).
    @ObservationIgnored private(set) var startCount = 0
    private(set) var transportName = "none"
    private(set) var keyStoreName = "none"
    /// This launch made the key (first start, or a clone's new key).
    private(set) var identityCreated = false
    /// What went wrong, in a sentence (the key store would not answer, the network said no). `nil` = nothing.
    private(set) var problem: String?
    /// How often the book changed, so a test can wait on it.
    private(set) var changes = 0
    /// The text records seen on the last pass (the test state counts the ones that were not Super Drop).
    private(set) var rejected = 0

    /// The computer the user clicked on the map (no action yet in NB1: it only shows which one is meant).
    private(set) var selected: SuperDropID?
    /// Where each computer on the map can be reached (Bonjour's service endpoint, or loopback in a test).
    @ObservationIgnored private var endpoints: [SuperDropID: NWEndpoint] = [:]
    /// NB8 (§15.1): the roads each computer on the map was seen on. Observed: the map shows the best of them.
    private(set) var roads: [SuperDropID: [SuperDropRoadEndpoint]] = [:]
    /// The port of this computer's own line (NB2), once it is listening.
    var linePort: UInt16? { transport?.listeningPort }
    @ObservationIgnored private var book: SuperDropPeerBook?
    /// NB10 (§17.3, §17.5): the places the person chose and when each computer was last seen, kept by ID in settings namespace `superdrop-arrangement`.
    @ObservationIgnored private let arrangementStore = SuperDropArrangementStore(settings: AppServices.shared.settings)
    private(set) var arrangement = SuperDropArrangementBook()
    /// The clock the map reads "Last seen …" against: set again every minute while the service runs (an `@Observable` so the words follow).
    private(set) var clock = Date()
    @ObservationIgnored private var clockTimer: Timer?
    /// Offline computers that were never on the map in this run (trusted ones from the last run) are shown only once the first look at the network has had time to find them.
    @ObservationIgnored private var settled = false
    /// How often a placement was saved / reset (test state).
    private(set) var placementsSaved = 0
    private(set) var arrangementResets = 0
    @ObservationIgnored private var transport: (any SuperDropTransport)?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored fileprivate var connectTLS: SuperDropTLS?
    @ObservationIgnored fileprivate var connectSessions: [SuperDropConnectSession] = []
    @ObservationIgnored fileprivate var pathMonitor: NWPathMonitor?
    fileprivate var pathSatisfied: Bool?
    @ObservationIgnored fileprivate var pathSeen = false
    /// NB12 (§19.1.2): the system said "policy denied": the person has not allowed this app on the local network.
    private(set) var localNetworkRefused = false
    /// NB12 (§19.6): the computers on the map that cannot work with this one, and why (from their announcement, or from a hello that failed on the line).
    private(set) var incompatible: [SuperDropID: SuperDropIncompatibility] = [:]
    /// NB12 (§19.4): computers the person added by a typed address. `live` answered in this run; the others are remembered (grey on the map until they answer).
    private(set) var typedLive: [SuperDropID: TypedComputer] = [:]
    private(set) var typedBook = SuperDropTypedBook()
    @ObservationIgnored let typedStore = SuperDropTypedStore(settings: AppServices.shared.settings)
    /// When this run started looking (the checklist's "Still looking…" is about it).
    private(set) var startedAt: Date?
    /// A computer on the map every connection to failed (NB12 §19.1.7): the names (set by `noteUnreachable`).
    private(set) var unreachable: Set<SuperDropID> = []
    /// Whether a computer was ever on the map in this run.
    private(set) var sawComputer = false
    /// Quiet retries made and held back by the rule (test state).
    private(set) var typedRetries = 0
    private(set) var typedRetriesSkipped = 0
    /// How often a typed connection was tried, and what the last one said (test state).
    private(set) var connectLog: [[String: String]] = []

    struct TypedComputer: Equatable {
        var hello: SuperDropHello
        var endpoint: NWEndpoint
        var address: String
    }

    private init() {}

    func select(_ id: SuperDropID?) { selected = id }

    var isUsed: Bool { AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings()).used }

    /// NB11: true once Super Drop is running or was used before; reads no disk while it runs, and `started` is observable, so a view that asks follows it.
    /// A person who never opened Super Drop gets false: nothing of NB11 (sidebar rows, the stack's menu, the "No computers" lines) shows or starts anything.
    var isInUse: Bool { started || isUsed }

    /// Called from the feature at launch: a user who opened the map before is announced from the start.
    func startIfUsed() { if isUsed { start() } }

    /// Make or read the identity and begin announcing and searching. Does nothing a second time.
    /// **NB3b:** the login helper may be announcing this very ID (the app was closed): the app waits up to 3 s for the helper to let go of
    /// `announcing.lock` — it does within half a second of seeing `app.lock` — and holds that lock while it announces.
    func start() {
        guard !started, !claiming else { return }
        claiming = true
        SuperDropBackground.shared.claimAnnouncing { [weak self] in
            guard let self else { return }
            claiming = false
            begin()
        }
    }

    @ObservationIgnored private var claiming = false
    @ObservationIgnored private var keyStore: (any SuperDropKeyStore)?
    /// NB14 (§21.3): the identity key, for the one thing that signs with it besides the TLS line — the share channel's handshake. Never shown, never in a state.
    @ObservationIgnored private(set) var identityKey: P256.Signing.PrivateKey?

    /// NB3b: the Keychain item of a build with a Team ID must list the helper among the programs that may read it without a question.
    /// A file store (every other build) has nothing to do.
    func trustHelper(_ helper: URL?) {
        guard let helper, let keychain = keyStore as? SuperDropKeychainKeyStore else { return }
        do { try keychain.trust(helper: SuperDropHelperBundle.executableURL(inApp: SuperDropHelperBundle.appURL(containing: helper) ?? Bundle.main.bundleURL)) } catch {
            problem = String(localized: "The Super Drop helper could not be allowed to read the key: \((error as? SuperDropKeyStoreError)?.description ?? error.localizedDescription)")
        }
    }

    private func begin() {
        startCount += 1
        guard !started else { return }
        let environment = AppServices.shared.environment
        // the Keychain only for a Team-ID-signed build (a rebuild of an ad-hoc one would raise a Keychain question every time); never in a test.
        // A new item lists the login helper (NB3b) so it reads the same key without a question.
        let helperExecutable = SuperDropBackground.shared.helperURL.flatMap { SuperDropHelperBundle.appURL(containing: $0) }.map { SuperDropHelperBundle.executableURL(inApp: $0) }
        let store = SuperDropMachine.keyStore(environment: environment, teamID: AppTrust.ownTeamID(), helper: helperExecutable)
        keyStore = store
        keyStoreName = store.name
        let identity: SuperDropIdentity
        do {
            identity = try SuperDropIdentity.loadOrCreate(store: store, hardwareID: SuperDropMachine.hardwareID(environment: environment))
        } catch {
            // §3.3: nothing is made over a key that cannot be read, so Super Drop stays off and says why
            problem = String(localized: "Super Drop is off: \((error as? SuperDropKeyStoreError)?.description ?? error.localizedDescription)")
            SuperDropBackground.shared.releaseAnnouncing()
            return
        }
        started = true
        identityKey = identity.key
        startedAt = Date()
        localNetworkRefused = false
        SuperDropVersions.configure(
            supported: environment.isE2E ? environment.superDropProtocols : nil,
            appVersion: .some(environment.isE2E ? (environment.superDropAppVersion ?? Self.bundleVersion) : Self.bundleVersion))
        typedBook = typedStore.book()
        identityCreated = identity.isNew
        var settings = AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings())
        if !settings.used {
            settings.used = true
            try? AppServices.shared.settings.set("superdrop", settings)
        }

        let model = SuperDropMachine.modelHint()
        let profile = SuperDropProfileCenter.shared.profile
        let me = Me(
            id: identity.id, name: profile.effectiveName(computerName: SuperDropMachine.computerName(environment: environment), id: identity.id),
            os: .mac, model: model, colour: profile.colour)
        self.me = me
        arrangement = arrangementStore.book()
        var peerBook = SuperDropPeerBook(me: me.id)
        peerBook.placements = arrangement.placements
        book = peerBook
        loadHelperCache(me: me.id)
        clock = Date()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tickMinute() } }
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
        // trusted computers from the last run that are not announcing now come onto the map (grey) once the network has had a moment to answer
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(AppServices.shared.environment.isE2E ? 2 : 4))
            guard let self, started else { return }
            settled = true
            applyRecords()
            retryTyped()
        }
        // NB9: the mode of the network this Mac is on, read before the first announcement (a new network starts as "Nobody": nothing is announced)
        let visibility = SuperDropVisibilityCenter.shared
        visibility.start()
        let mode = visibility.mode
        let hello = Self.helloOrBare(me, mode: mode)

        let transport = makeTransport(environment: environment)
        self.transport = transport
        transportName = transport.name
        let tls = try? SuperDropTLS(key: identity.key)
        connectTLS = tls
        SuperDropExchanges.shared.configure(tls: tls, me: me)
        startPathMonitor()
        launch(transport, hello: hello, mode: mode)
        SuperDropBluetoothCenter.shared.reconcile()  // NB13: only a person who turned Bluetooth on gets a radio (§20.1)
        // a goodbye for the others: the service leaves with the process (Bonjour does it itself; the shared folder needs the file removed)
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
    }

    /// The hello to announce in `mode`; a computer that announces nothing still needs one to start the transport with.
    private static func helloOrBare(_ me: Me, mode: SuperDropVisibility) -> SuperDropHello {
        Self.hello(me, mode: mode) ?? SuperDropHello(id: me.id, name: me.name, os: me.os, model: me.model, appVersion: SuperDropVersions.appVersion, oldestVersion: SuperDropVersions.oldest)
    }

    /// The e2e stand-in Wi-Fi (NB14) moved this computer to another network: the shared folder its directory transport uses.
    @ObservationIgnored private var networkDirOverride: URL?

    private func makeTransport(environment: AppEnvironment) -> any SuperDropTransport {
        if let folder = networkDirOverride ?? environment.superDropNetworkDir, environment.isE2E {
            return SuperDropDirectoryTransport(folder: folder, roads: environment.superDropRoads, preferredPort: environment.superDropDefaultPort.map { UInt16($0) }) { folder, changed in
                let token = AppServices.shared.directories.watcher.watch(folder, handler: changed)
                return { token.cancel() }
            }
        } else if environment.isE2E, !environment.superDropRealBonjour {
            return SuperDropSilentTransport()
        } else {
            return SuperDropBonjourTransport()
        }
    }

    private func launch(_ transport: any SuperDropTransport, hello: SuperDropHello, mode: SuperDropVisibility) {
        transport.start(
            hello: hello, announcing: mode != .nobody,
            parameters: { SuperDropExchanges.shared.listenerParameters() },
            onConnection: { SuperDropExchanges.shared.accept(connection: $0) },
            onResults: { [weak self] records in self?.found(records) },
            onStatus: { [weak self] status in
                guard let self else { return }
                advertising = status.advertising
                browsing = status.browsing
                problem = status.problem  // cleared when the part that had it is ready again
                if localNetworkRefused != status.localNetworkRefused { localNetworkRefused = status.localNetworkRefused }
            })
    }

    /// **e2e only (NB14):** the stand-in Wi-Fi joined this computer to another network, which here is another shared folder: the directory transport is stopped and made
    /// again on that folder (the radio, the trust and the map's other state stay), so the computers of the new network appear and the old ones go. Nothing else moves.
    func e2eMoveNetwork(to folder: URL) {
        let environment = AppServices.shared.environment
        guard environment.isE2E, started, let me, transport is SuperDropDirectoryTransport else { return }
        transport?.stop()
        networkDirOverride = folder
        let made = makeTransport(environment: environment)
        transport = made
        transportName = made.name
        let mode = SuperDropVisibilityCenter.shared.mode
        launch(made, hello: Self.helloOrBare(me, mode: mode), mode: mode)
    }

    /// What the map says about the way to a computer: "Cable", "Wi-Fi", or nil when it cannot be told (§15.1).
    func shownRoad(of id: SuperDropID) -> SuperDropRoadKind? { SuperDropRoads.shown((roads[id] ?? []).map { SuperDropRoad(kind: $0.kind) }) }
    /// The roads to a computer, best first (§15.1).
    func orderedRoads(of id: SuperDropID) -> [SuperDropRoadEndpoint] {
        (roads[id] ?? []).enumerated().sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
    }
    /// e2e (NB8): plug a road in or pull one out of THIS computer's announcement (`superdrop.test.add-road` / `remove-road`).
    func testRoad(_ kind: SuperDropRoadKind, plugged: Bool) {
        guard let transport = transport as? SuperDropDirectoryTransport else { return }
        if plugged { transport.addRoad(kind) } else { transport.removeRoad(kind) }
    }
    var declaredRoadTokens: [String] { (transport as? SuperDropDirectoryTransport)?.declaredRoads.map(\.token) ?? [] }

    /// Where to connect to a computer on the map (nil: it announced no way in).
    func endpoint(of id: SuperDropID) -> NWEndpoint? { endpoints[id] }
    /// For the test state: where each computer on the map is reached, as text.
    var endpointTexts: [String: String] { Dictionary(uniqueKeysWithValues: endpoints.map { ($0.key.string, "\($0.value)") }) }

    /// The hello this computer announces in `mode` (§16.2); `nil` = nothing at all.
    static func hello(_ me: Me, mode: SuperDropVisibility) -> SuperDropHello? {
        guard let wire = mode.wire else { return nil }
        return SuperDropHello(
            id: me.id, name: me.name, os: me.os, model: me.model, visibility: wire, colour: me.colour,
            appVersion: SuperDropVersions.appVersion, oldestVersion: SuperDropVersions.oldest)
    }

    /// The app's version as the hello says it (`av`): the bundle's short version when it is a good one.
    static var bundleVersion: String? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap { SuperDropAppVersion.valid($0) }
    }

    /// NB10 (§17.6): the person chose another name or colour (Settings, or this Mac's menu on the map): announce the new hello within a moment and let
    /// every line that says this Mac's name use it. A trusted computer keeps what it stored for this one until it hears an authenticated hello (NB7).
    func profileChanged() {
        guard started, var me else { return }
        let profile = SuperDropProfileCenter.shared.profile
        me.name = profile.effectiveName(computerName: SuperDropMachine.computerName(environment: AppServices.shared.environment), id: me.id)
        me.colour = profile.colour
        guard me != self.me else { return }
        self.me = me
        SuperDropExchanges.shared.meChanged(me)
        if let transport { transport.setAnnouncement(Self.hello(me, mode: SuperDropVisibilityCenter.shared.mode)) }
        profileRepublished += 1
    }

    /// How often the announcement was changed for a new name or colour (test state).
    private(set) var profileRepublished = 0

    // MARK: NB10: arrangement

    /// The person dropped a computer's node at a place (§17.3): it is settled (nearest free spot) and kept. `shrink` is what the map drew its rings at.
    @discardableResult
    func place(_ id: SuperDropID, wanted: SuperDropPlacement, shrink: Double) -> SuperDropPlacement? {
        guard var book, book.peers[id] != nil else { return nil }
        let geometry = SuperDropArrangement(shrink: shrink)
        let others = otherPoints(excluding: id, in: book, geometry: geometry)
        let settled = geometry.settle(wanted, others: others)
        book.placements[id] = settled
        self.book = book
        arrangement = arrangementStore.update { $0.setPlacement(settled, for: id, at: Date()) }
        placementsSaved += 1
        publish(book)
        SuperDropBluetoothCenter.shared.handPlaced(id)
        return settled
    }

    /// Where the others are on the map now (their block centres), so a dropped node never lands on one.
    func otherPoints(excluding id: SuperDropID?, in book: SuperDropPeerBook? = nil, geometry: SuperDropArrangement) -> [SuperDropPoint] {
        guard let book = book ?? self.book else { return [] }
        return book.peers.values.filter { $0.id != id }.map { peer in
            peer.shownPlace.map { geometry.point(of: $0) } ?? geometry.point(ofSlot: peer.slot)
        }
    }

    /// Reset Arrangement (§17.3): every computer goes back to the places it is given by itself. The last-seen dates stay.
    func resetArrangement() {
        guard var book else { return }
        book.resetPlacements()
        self.book = book
        arrangement = arrangementStore.update { $0.resetPlacements() }
        arrangementResets += 1
        SuperDropBluetoothCenter.shared.resetAnchors()
        publish(book)
    }

    /// Whether any computer on the map was put there by hand (the map offers Reset Arrangement then).
    var hasHandPlaced: Bool { peers.contains { $0.placement != nil } }

    private func publish(_ book: SuperDropPeerBook) {
        changes += 1
        let ordered = book.ordered
        if ordered != peers { peers = ordered }
    }

    private func tickMinute() {
        clock = Date()
    }

    /// NB9: the person chose another mode, or the network changed: announce the new hello (or none) within a moment (§16.1), and draw again what the others show.
    func visibilityChanged() {
        SuperDropBluetoothCenter.shared.reconcile()  // NB13: Nobody sends no signal (§20.1)
        guard started, let me, let transport else { return }
        let mode = SuperDropVisibilityCenter.shared.mode
        transport.setAnnouncement(Self.hello(me, mode: mode))
        visibilityRepublished += 1
        SuperDropExchanges.shared.refreshHiddenPauses()
        retryTyped()
    }

    /// How often the announcement was changed for a new mode (test state).
    private(set) var visibilityRepublished = 0

    /// The trust book changed: a computer that shows itself to trusted computers only appears or disappears, under the name stored for it (§16.3).
    func trustChanged() {
        applyRecords()
        SuperDropExchanges.shared.refreshHiddenPauses()
    }

    /// NB13: Bluetooth knows something new (a layout, a computer heard on another network): put it on the map.
    func bluetoothChanged() {
        guard started else { return }
        applyRecords()
    }

    func stop() {
        rememberSeen()
        pathMonitor?.cancel()
        pathMonitor = nil
        for session in connectSessions { session.cancel() }
        connectSessions = []
        clockTimer?.invalidate()
        clockTimer = nil
        settled = false
        transport?.stop()
        transport = nil
        SuperDropBackground.shared.releaseAnnouncing()  // after the transport: the helper takes the same name next
        started = false
        advertising = false
        browsing = false
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminationObserver = nil
    }

    /// The whole set of records the network shows now: everything that is a Super Drop computer other than me is on the map, everything
    /// that was and is not any more is off it.
    /// Quitting: every computer announcing right now was seen now (the dates are the ones "Last seen" will say next run).
    private func rememberSeen() {
        guard let book else { return }
        let now = Date()
        let live = book.peers.values.filter { !$0.isOffline && !fromHelper.contains($0.id) }  // a computer only the helper's cache drew was not seen by this run
        guard !live.isEmpty else { return }
        arrangement = arrangementStore.update { for peer in live { $0.noteSeen(peer.id, at: now, os: peer.hello.os.token, model: peer.hello.model) } }
    }

    private func found(_ records: [SuperDropFound]) {
        // NB15 test seam (`SE_SUPERDROP_DISCOVERY_DELAY_MS`, e2e only): the app's own discovery answers this long after the start, so a test can look at the
        // map while only the helper's cache has spoken (§22.5)
        let hold = discoveryHold
        if let startedAt, hold > 0, Date().timeIntervalSince(startedAt) < hold {
            heldRecords = records
            if !releaseScheduled {
                releaseScheduled = true
                let wait = hold - Date().timeIntervalSince(startedAt)
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0, wait)))
                    guard let self, started else { return }
                    releaseScheduled = false
                    if let held = heldRecords { heldRecords = nil; lastRecords = held; applyRecords() }
                }
            }
            return
        }
        lastRecords = records
        applyRecords()
    }

    private var discoveryHold: TimeInterval { Double(AppServices.shared.environment.superDropDiscoveryDelayMilliseconds ?? 0) / 1000 }
    @ObservationIgnored private var heldRecords: [SuperDropFound]?
    /// Test state: the seam is holding the discovery's answers back right now.
    var discoveryHeldNow: Bool { heldRecords != nil || (startedAt.map { discoveryHold > 0 && Date().timeIntervalSince($0) < discoveryHold } ?? false) }
    @ObservationIgnored private var releaseScheduled = false

    // MARK: NB15 (§22.5): the map is ready before it is opened

    /// How long a send to a computer drawn from the helper's cache waits for the app's own discovery to find it.
    static let liveEndpointWaitSeconds = 8.0
    /// How long a cached computer stays drawn as "seen a moment ago" without the app's own discovery confirming it (after the discovery's own start).
    static let cacheGraceSeconds = 10.0

    /// The computers the login helper saw within a minute and that are still trusted, drawn at once, with NO endpoint: they are not sent to before the
    /// network answers. Cleared one by one as the discovery confirms them, and all of them when the grace runs out.
    private(set) var fromHelper: Set<SuperDropID> = []
    @ObservationIgnored private var cachePlan = SuperDropCachePlan()
    @ObservationIgnored private var cacheUntil = Date.distantPast
    /// Test state: what the cache drew and what became of it.
    @ObservationIgnored private(set) var cacheDrawn = 0
    @ObservationIgnored private(set) var cacheConfirmed = 0
    @ObservationIgnored private var cacheConfirmedIDs = Set<SuperDropID>()

    private func loadHelperCache(me: SuperDropID) {
        let cache = SuperDropReadyInBackground.shared.readCache()
        let trust = SuperDropTrust.shared.book
        cachePlan = SuperDropCachePlan.make(
            cache: cache, me: me.string, isTrusted: { text in SuperDropID.parse(text).map { trust.isTrusted($0) } ?? false },
            isBlocked: { text in SuperDropID.parse(text).map { trust.isBlocked($0) } ?? false },
            now: Date().timeIntervalSince1970, discoveryConfirmed: false)
        cacheUntil = Date().addingTimeInterval(discoveryHold + Self.cacheGraceSeconds)
        guard !cachePlan.live.isEmpty else { return }
        applyRecords()  // drawn at once: with no record from the network yet nothing else would draw them before the settle task, a moment later
        Task { [weak self] in
            try? await Task.sleep(for: .seconds((self?.discoveryHold ?? 0) + Self.cacheGraceSeconds + 0.2))
            guard let self, started else { return }
            applyRecords()
        }
    }

    private func cachedHello(_ entry: SuperDropHelperCacheEntry, id: SuperDropID, trust: SuperDropTrustBook) -> SuperDropHello {
        let stored = trust.trustedEntry(id)?.name ?? ""
        let name = !stored.isEmpty ? stored : (entry.name.isEmpty ? SuperDropName.fallback(for: id) : entry.name)
        return SuperDropHello(id: id, name: name, os: SuperDropOS(token: entry.os), model: entry.model, colour: entry.colour)
    }

    @ObservationIgnored private var lastRecords: [SuperDropFound] = []
    /// Computers on the map that were put there by a typed address (and are not announcing themselves).
    private(set) var addedByAddress: Set<SuperDropID> = []
    /// Computers whose hello failed on a line (this one speaks no version of theirs): kept for this run (§19.6).
    @ObservationIgnored private var flaggedIncompatible: [SuperDropID: SuperDropIncompatibility] = [:]
    /// Computers that announce for trusted computers only and are not trusted here: counted for the test state, never drawn (§16.3).
    private(set) var hiddenByMode = 0
    /// Tests only (`SE_E2E=1`): where the computers that are not drawn could be reached - what a stranger that already knew the address would use.
    private(set) var hiddenForTests: [SuperDropID: (hello: SuperDropHello, endpoint: NWEndpoint)] = [:]

    private func applyRecords() {
        let records = lastRecords
        guard var book else { return }
        let trust = SuperDropTrust.shared.book
        var hiddenNow = 0
        var hellos: [SuperDropHello] = []
        var seen = Set<SuperDropID>()
        var drawn = Set<SuperDropID>()
        var notSuperDrop = 0
        var reach: [SuperDropID: NWEndpoint] = [:]
        var hiddenReach: [SuperDropID: (hello: SuperDropHello, endpoint: NWEndpoint)] = [:]
        var seenRoads: [SuperDropID: [SuperDropRoadEndpoint]] = [:]
        for record in records {
            switch SuperDropHello.decode(txt: record.txt) {
            case .success(let raw):
                guard raw.id != book.me, seen.insert(raw.id).inserted else { continue }  // two services of one ID: the first one counts
                guard let hello = SuperDropReader.shown(raw, trust: trust) else {
                    hiddenNow += 1
                    if AppServices.shared.environment.isE2E, let endpoint = record.endpoint { hiddenReach[raw.id] = (raw, endpoint) }
                    continue
                }
                drawn.insert(hello.id)
                hellos.append(hello)
                if let endpoint = record.endpoint { reach[hello.id] = endpoint }
                seenRoads[hello.id] = record.roads
            case .failure: notSuperDrop += 1
            }
        }
        let now = Date()
        // NB12 (§19.4): a computer the person added by its address is on the map while it answers there, even when the network does not show it
        var viaAddress = Set<SuperDropID>()
        for (id, typed) in typedLive where !drawn.contains(id) && !trust.isBlocked(id) {
            drawn.insert(id)
            hellos.append(typed.hello)
            reach[id] = typed.endpoint
            viaAddress.insert(id)
        }
        addedByAddress = viaAddress
        // NB15 (§22.5): what the helper saw within a minute is on the map until the discovery answers for it (it then draws it itself) or the grace runs out
        var fromCache = Set<SuperDropID>()
        var cacheSeen: [SuperDropID: Date] = [:]
        let cacheOpen = Date() < cacheUntil
        for entry in cachePlan.live + cachePlan.grey {
            guard let id = SuperDropID.parse(entry.id), trust.isTrusted(id), !trust.isBlocked(id), id != book.me else { continue }
            cacheSeen[id] = Date(timeIntervalSince1970: entry.seen)
            if cachePlan.live.contains(where: { $0.id == entry.id }), cacheOpen, !drawn.contains(id) {
                drawn.insert(id)
                hellos.append(cachedHello(entry, id: id, trust: trust))
                fromCache.insert(id)
            } else if drawn.contains(id), cacheConfirmedIDs.insert(id).inserted {
                cacheConfirmed += 1
            }
        }
        if fromCache != fromHelper { fromHelper = fromCache }
        cacheDrawn = max(cacheDrawn, fromCache.count)
        // what each computer on the map says about the versions it speaks (§19.5)
        var compat: [SuperDropID: SuperDropIncompatibility] = [:]
        for hello in hellos {
            let verdict = SuperDropCompatibility.decide(mine: SuperDropVersions.supported, newest: hello.version, oldest: hello.oldestVersion)
            if !verdict.works { compat[hello.id] = SuperDropIncompatibility(verdict: verdict, appVersion: hello.appVersion) }
        }
        for (id, flagged) in flaggedIncompatible where compat[id] == nil && drawn.contains(id) { compat[id] = flagged }
        if compat != incompatible { incompatible = compat }
        if !hellos.isEmpty { sawComputer = true }
        // the ones that left go first, so a place they free can go to a computer that was waiting for one (the map's cap)
        for id in Array(book.peers.keys) where !drawn.contains(id) {  // a computer that is now hidden (§16.2) leaves like one that is gone
            // NB10 (§17.5): unless the person trusts it - then it stays, grey, with the time it was last seen
            if let peer = book.peers[id], (trust.isTrusted(id) || typedBook.entry(id) != nil), !trust.isBlocked(id) {
                var hello = peer.hello
                if let entry = trust.trustedEntry(id), !entry.name.isEmpty { hello.name = entry.name }
                if peer.lastSeen == nil { arrangement = arrangementStore.update { $0.noteSeen(id, at: now, os: hello.os.token, model: hello.model) } }
                let seenAt = peer.lastSeen ?? cacheSeen[id].map { min($0, now) } ?? now
                if book.markOffline(hello, lastSeen: seenAt) != .unchanged { changes += 1 }
            } else if book.remove(id) != .unchanged {
                changes += 1
            }
        }
        // trusted computers the last run knew and that are not announcing now (shown once the network has had a moment)
        if settled {
            for entry in typedBook.entries where !drawn.contains(entry.id) && book.peers[entry.id] == nil && !trust.isBlocked(entry.id) && entry.id != book.me {
                let hello = SuperDropHello(
                    id: entry.id, name: entry.name.isEmpty ? SuperDropName.fallback(for: entry.id) : entry.name, os: SuperDropOS(token: entry.os), model: entry.model)
                if book.markOffline(hello, lastSeen: min(entry.lastSeen, now)) != .unchanged { changes += 1 }
            }
            for entry in trust.trusted where !drawn.contains(entry.id) && book.peers[entry.id] == nil && !trust.isBlocked(entry.id) {
                guard entry.id != book.me, let known = arrangement.entry(entry.id) else { continue }
                let hello = SuperDropHello(
                    id: entry.id, name: entry.name.isEmpty ? SuperDropName.fallback(for: entry.id) : entry.name,
                    os: known.os.map { SuperDropOS(token: $0) } ?? .other("other"), model: known.model)
                if book.markOffline(hello, lastSeen: min(known.seen, now)) != .unchanged { changes += 1 }
            }
        }
        // NB13 (§20.9): a trusted computer heard by Bluetooth that is not on this network's map is on the map as "On another network" (dotted, Send dimmed)
        let bluetooth = SuperDropBluetoothCenter.shared
        var elsewhere = Set<SuperDropID>()
        for id in bluetooth.heardTrusted where !drawn.contains(id) && !trust.isBlocked(id) && id != book.me {
            elsewhere.insert(id)
            if book.peers[id] == nil, let entry = trust.trustedEntry(id) {
                let known = arrangement.entry(id)
                let hello = SuperDropHello(
                    id: id, name: entry.name.isEmpty ? SuperDropName.fallback(for: id) : entry.name,
                    os: known?.os.map { SuperDropOS(token: $0) } ?? .other("other"), model: known?.model)
                if book.markOffline(hello, lastSeen: now) != .unchanged { changes += 1 }
            }
        }
        // NB16 (§23.2): a trusted computer a passed-on message names, that this Mac does not hear itself and that is not on the network, is on the map as "Reached through …"
        var throughOthers: [SuperDropID: (relay: String, steps: Int)] = [:]
        for (id, reach) in SuperDropPassOnCenter.shared.reachedNow where !drawn.contains(id) && !elsewhere.contains(id) && !trust.isBlocked(id) && id != book.me {
            throughOthers[id] = (reach.relay, reach.steps)
            if book.peers[id] == nil, let entry = trust.trustedEntry(id) {
                let known = arrangement.entry(id)
                let hello = SuperDropHello(
                    id: id, name: entry.name.isEmpty ? SuperDropName.fallback(for: id) : entry.name,
                    os: known?.os.map { SuperDropOS(token: $0) } ?? .other("other"), model: known?.model)
                if book.markOffline(hello, lastSeen: reach.heardAt) != .unchanged { changes += 1 }
            }
        }
        for hello in hellos where book.upsert(hello) != .unchanged { changes += 1 }
        if book.setAnotherNetwork(elsewhere) { changes += 1 }
        if book.setReachedThrough(throughOthers) { changes += 1 }
        if book.setLayoutPlaces(bluetooth.layoutPlacesNow) { changes += 1 }
        // what the arrangement book remembers about the computers announcing now (written at most once a minute per computer)
        for hello in hellos {
            let stored = arrangement.entry(hello.id)
            if stored == nil || now.timeIntervalSince(stored!.seen) > 60 || stored!.os != hello.os.token || stored!.model != hello.model {
                arrangement = arrangementStore.update { $0.noteSeen(hello.id, at: now, os: hello.os.token, model: hello.model) }
            }
        }
        rejected = notSuperDrop
        hiddenByMode = hiddenNow
        hiddenForTests = hiddenReach
        endpoints = reach
        let before = roads
        if seenRoads != roads { roads = seenRoads }
        for (id, now) in seenRoads where before[id] != now { SuperDropExchanges.shared.roadsChanged(of: id, now: orderedRoads(of: id), before: before[id] ?? []) }
        self.book = book
        let ordered = book.ordered
        if let selected, book.peers[selected] == nil { self.selected = nil }
        if ordered != peers { peers = ordered }
    }
}

/// Settings namespace `superdrop`.
struct SuperDropSettings: Codable, Equatable {
    /// The map was opened once: from now on the app announces itself at launch.
    var used = false
    /// NB3: the line under the map about notifications was dismissed.
    var notificationsLineDismissed = false
    /// NB3b: the line "Receive files even when Super Explorer is closed" was turned on or dismissed.
    var backgroundLineDismissed = false
    /// NB15: the offer "Keep the map ready while Super Explorer is closed?" (Bluetooth on, the background switch off) was answered or dismissed.
    var readyOfferDismissed = false

    init(used: Bool = false, notificationsLineDismissed: Bool = false, backgroundLineDismissed: Bool = false, readyOfferDismissed: Bool = false) {
        self.used = used
        self.notificationsLineDismissed = notificationsLineDismissed
        self.backgroundLineDismissed = backgroundLineDismissed
        self.readyOfferDismissed = readyOfferDismissed
    }

    /// A file written before NB3 has no `notificationsLineDismissed`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        used = (try? c.decodeIfPresent(Bool.self, forKey: .used)) ?? false
        notificationsLineDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .notificationsLineDismissed)) ?? false
        backgroundLineDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .backgroundLineDismissed)) ?? false
        readyOfferDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .readyOfferDismissed)) ?? false
    }
}

// MARK: NB12: typed addresses, versions and the checklist's facts

extension SuperDropService {
    /// How a typed connection ended, in the words the sheet shows.
    enum ConnectOutcome: Equatable {
        case added(name: String)
        case alreadyOnMap(name: String)
        case failed(String)
    }

    /// The number this Mac listens on and where other computers reach it: "192.168.1.23", with ":port" only when the port is not the default (§19.3).
    var myAddressText: String? {
        guard started, let port = linePort else { return nil }
        let environment = AppServices.shared.environment
        // only under e2e with a folder for a network the computers are on this very Mac: loopback is the one address that works there; a real run never shows it
        let hosts = environment.isE2E && environment.superDropNetworkDir != nil ? ["127.0.0.1"] : SuperDropMyAddress.lanIPv4s()
        return SuperDropLocalAddresses.text(addresses: hosts, port: Int(port))
    }

    /// NB16: the passed-on picture changed (a far computer appeared, moved on or was lost): the map is drawn again.
    func passOnChanged() { applyRecords() }

    /// NB16 (§23.8): can an ordinary line reach `id` at `endpoint` right now? A bare connection and hello, nothing sent (what a typed address does).
    func probeRoad(to endpoint: NWEndpoint, expecting id: SuperDropID, completion: @escaping @MainActor (Bool) -> Void) {
        guard started, let connectTLS else {
            completion(false)
            return
        }
        let session = SuperDropConnectSession(endpoint: endpoint, tls: connectTLS, expecting: id, timeoutSeconds: 2)
        connectSessions.append(session)
        session.onResult = { [weak self, weak session] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self, let session { self.connectSessions.removeAll { $0 === session } }
                    if case .found = result { completion(true) } else { completion(false) }
                }
            }
        }
        session.start()
    }


    /// Reach the computer at an address the person typed (§19.4): an ordinary line, the certificate gives its ID, its hello says who it is; nothing is sent.
    /// It never skips what the other computer decides (it may refuse), and what this Mac decides (a blocked computer is not added).
    /// `expecting`: the ID the computer at this address had (a quiet retry of a remembered one): the handshake refuses any other certificate, so nothing is read from it, sent to it or added.
    func connect(typed text: String, quiet: Bool = false, expecting: SuperDropID? = nil, completion: @escaping @MainActor (ConnectOutcome) -> Void) {
        guard let address = SuperDropTypedAddress.parse(text), let endpoint = address.endpoint else {
            completion(.failed(SuperDropConnectText.notAnAddress))
            return
        }
        guard started, let connectTLS, let me else {
            completion(.failed(String(localized: "Super Drop isn’t running on this Mac.")))
            return
        }
        let session = SuperDropConnectSession(endpoint: endpoint, tls: connectTLS, expecting: expecting)
        connectSessions.append(session)
        session.onResult = { [weak self, weak session] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let session { self.connectSessions.removeAll { $0 === session } }
                    completion(self.finishConnect(result, address: address, endpoint: endpoint, me: me.id, quiet: quiet))
                }
            }
        }
        session.start()
    }

    private func finishConnect(_ result: SuperDropConnectResult, address: SuperDropTypedAddress, endpoint: NWEndpoint, me: SuperDropID, quiet: Bool) -> ConnectOutcome {
        let shown = address.text
        func log(_ outcome: String) {
            connectLog.append(["address": shown, "outcome": outcome, "quiet": quiet ? "yes" : "no"])
            if connectLog.count > 40 { connectLog.removeFirst(connectLog.count - 40) }
        }
        switch result {
        case .found(let info):
            if info.id == me {
                log("self")
                return .failed(String(localized: "That’s this Mac."))
            }
            let name = info.name.isEmpty ? SuperDropName.fallback(for: info.id) : info.name
            if SuperDropTrust.shared.isBlocked(info.id) {
                log("blocked")
                return .failed(String(localized: "“\(name)” is blocked on this Mac. Unblock it in Settings ▸ Super Drop first."))
            }
            let versions = info.versions.isEmpty ? [1] : info.versions
            let hello = SuperDropHello(
                version: versions.max() ?? 1, id: info.id, name: name, os: SuperDropOS(token: info.os), appVersion: info.appVersion, oldestVersion: versions.min() ?? 1)
            let wasOnMap = peers.contains { $0.id == info.id && !$0.isOffline } && typedLive[info.id] == nil
            typedLive[info.id] = TypedComputer(hello: hello, endpoint: endpoint, address: address.text)
            let entry = SuperDropTypedEntry(
                id: info.id, name: name, os: info.os, address: address.text, lastSeen: Date(), appVersion: info.appVersion, networks: currentNetworkFingerprints())
            typedBook = typedStore.update { $0.remember(entry) }
            unreachable.remove(info.id)
            applyRecords()
            log(wasOnMap ? "already" : "added")
            return wasOnMap ? .alreadyOnMap(name: name) : .added(name: name)
        case .refused:
            log("refused")
            return .failed(SuperDropConnectText.notTaken(shown))
        case .notSuperDrop:
            log("not-super-drop")
            return .failed(SuperDropConnectText.notSuperDrop(shown))
        case .wrongComputer:
            log("wrong-computer")
            return .failed(SuperDropConnectText.tlsFailed(shown))
        case .tlsFailed:
            log("tls")
            return .failed(SuperDropConnectText.tlsFailed(shown))
        case .noAnswer:
            log("no-answer")
            return .failed(SuperDropConnectText.nothingAnswered(shown))
        }
    }

    /// Quietly try every remembered computer again (at launch and when the network changes): the ones that answer are on the map; the others stay grey. No sheet, no word.
    /// §19.4: a retry shows this Mac's certificate to whatever answers at the address, so `SuperDropTypedRetry` decides first: not while this Mac is hidden on this network, only
    /// trusted computers while it shows itself to those, and only on a network the computer answered on. The handshake then accepts that computer's ID and no other.
    /// A never-used user has no service (`started`) and no remembered computers.
    func retryTyped() {
        guard started, isInUse else { return }
        let visibility = SuperDropVisibilityCenter.shared
        guard !visibility.isPending else { return }
        let networks = currentNetworkFingerprints()
        let trust = SuperDropTrust.shared
        for entry in typedBook.entries where typedLive[entry.id] == nil && !trust.isBlocked(entry.id) {
            guard SuperDropTypedRetry.mayRetry(entry: entry, mode: visibility.mode, entryIsTrusted: trust.isTrusted(entry.id), currentNetworks: networks) else {
                typedRetriesSkipped += 1
                continue
            }
            typedRetries += 1
            connect(typed: entry.address, quiet: true, expecting: entry.id) { _ in }
        }
    }

    /// The networks this Mac is on now (fingerprints only; a link that cannot be told adds none).
    func currentNetworkFingerprints() -> [String] {
        SuperDropVisibilityCenter.shared.links.compactMap { $0.isPending ? nil : $0.fingerprint }
    }

    /// Take a computer off the map that was added by address, and forget its address (the node's menu: "Forget Address").
    func forgetTyped(_ id: SuperDropID) {
        typedLive[id] = nil
        typedBook = typedStore.update { $0.forget(id) }
        applyRecords()
    }

    func isTyped(_ id: SuperDropID) -> Bool { typedBook.entry(id) != nil }

    /// A connection to a computer on the map failed before it said anything (§19.1.7); any contact clears it.
    func noteUnreachable(_ id: SuperDropID, _ unreachableNow: Bool) {
        if unreachableNow { unreachable.insert(id) } else { unreachable.remove(id) }
    }

    /// A hello on a line showed no version in common: the computer is flagged on this Mac's map for this run (§19.6).
    func flagIncompatible(_ id: SuperDropID, versions: [Int]?, appVersion: String?) {
        let theirs = versions ?? [1]
        let verdict = SuperDropCompatibility.decide(mine: SuperDropVersions.supported, peer: theirs)
        guard !verdict.works else { return }
        flaggedIncompatible[id] = SuperDropIncompatibility(verdict: verdict, appVersion: appVersion.flatMap { SuperDropAppVersion.valid($0) })
        applyRecords()
    }

    /// The reason a computer on the map cannot be sent to, in a sentence (§19.6), or nil.
    func incompatibility(of id: SuperDropID) -> SuperDropIncompatibility? { incompatible[id] }

    // MARK: network path

    fileprivate func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let changed = self.pathSatisfied != satisfied
                    self.pathSatisfied = satisfied
                    if changed || self.pathSeen { SuperDropWhyModel.shared.networkChanged() }
                    if self.pathSeen && satisfied { self.retryTyped() }
                    self.pathSeen = true
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.superexplorer.superdrop.path"))
        pathMonitor = monitor
    }

    /// The checklist's facts that only this service knows (§19.2).
    func serviceFacts() -> SuperDropDiagnosisFacts {
        var facts = SuperDropDiagnosisFacts()
        facts.running = started ? .yes : .no
        facts.notRunningReason = started ? nil : problem
        facts.localNetworkAllowed = localNetworkRefused ? .no : (started ? .yes : .unknown)
        facts.onNetwork = pathSatisfied.map { $0 ? .yes : .no } ?? .unknown
        facts.visibility = SuperDropVisibilityCenter.shared.mode
        let live = peers.filter { !$0.isOffline }
        facts.computersOnMap = live.count
        facts.sawComputer = sawComputer
        facts.secondsLooking = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        facts.unreachable = live.filter { unreachable.contains($0.id) }.map { $0.hello.name }
        facts.incompatible = peers.compactMap { peer in
            incompatible[peer.id].map { SuperDropIncompatibleComputer(name: peer.hello.name, incompatibility: $0) }
        }
        return facts
    }
}

/// This Mac's own address for the line under its name (§19.3): the first IPv4 address of a wired or Wi-Fi interface that is not link-local.
enum SuperDropMyAddress {
    static func lanIPv4s() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var candidates: [(name: String, address: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            candidates.append((name, String(cString: host)))
        }
        return SuperDropLocalAddresses.choose(from: candidates)
    }
}
