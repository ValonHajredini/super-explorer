import AppKit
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
    }

    private(set) var me: Me?
    private(set) var peers: [SuperDropPeer] = []
    private(set) var advertising = false
    private(set) var browsing = false
    private(set) var started = false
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
    @ObservationIgnored private var transport: (any SuperDropTransport)?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    private init() {}

    func select(_ id: SuperDropID?) { selected = id }

    var isUsed: Bool { AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings()).used }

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

    /// NB3b: the Keychain item of a build with a Team ID must list the helper among the programs that may read it without a question.
    /// A file store (every other build) has nothing to do.
    func trustHelper(_ helper: URL?) {
        guard let helper, let keychain = keyStore as? SuperDropKeychainKeyStore else { return }
        do { try keychain.trust(helper: SuperDropHelperBundle.executableURL(inApp: SuperDropHelperBundle.appURL(containing: helper) ?? Bundle.main.bundleURL)) } catch {
            problem = String(localized: "The Super Drop helper could not be allowed to read the key: \((error as? SuperDropKeyStoreError)?.description ?? error.localizedDescription)")
        }
    }

    private func begin() {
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
        identityCreated = identity.isNew
        var settings = AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings())
        if !settings.used {
            settings.used = true
            try? AppServices.shared.settings.set("superdrop", settings)
        }

        let name = SuperDropName.clean(SuperDropMachine.computerName(environment: environment))
        let model = SuperDropMachine.modelHint()
        let me = Me(id: identity.id, name: name.isEmpty ? SuperDropName.fallback(for: identity.id) : name, os: .mac, model: model)
        self.me = me
        book = SuperDropPeerBook(me: me.id)
        // NB9: the mode of the network this Mac is on, read before the first announcement (a new network starts as "Nobody": nothing is announced)
        let visibility = SuperDropVisibilityCenter.shared
        visibility.start()
        let mode = visibility.mode
        let hello = Self.hello(me, mode: mode) ?? SuperDropHello(id: me.id, name: me.name, os: me.os, model: me.model)

        let transport: any SuperDropTransport
        if let folder = environment.superDropNetworkDir, environment.isE2E {
            transport = SuperDropDirectoryTransport(folder: folder, roads: environment.superDropRoads) { folder, changed in
                let token = AppServices.shared.directories.watcher.watch(folder, handler: changed)
                return { token.cancel() }
            }
        } else if environment.isE2E, !environment.superDropRealBonjour {
            transport = SuperDropSilentTransport()
        } else {
            transport = SuperDropBonjourTransport()
        }
        self.transport = transport
        transportName = transport.name
        let tls = try? SuperDropTLS(key: identity.key)
        SuperDropExchanges.shared.configure(tls: tls, me: me)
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
            })
        // a goodbye for the others: the service leaves with the process (Bonjour does it itself; the shared folder needs the file removed)
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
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
        return SuperDropHello(id: me.id, name: me.name, os: me.os, model: me.model, visibility: wire)
    }

    /// NB9: the person chose another mode, or the network changed: announce the new hello (or none) within a moment (§16.1), and draw again what the others show.
    func visibilityChanged() {
        guard started, let me, let transport else { return }
        let mode = SuperDropVisibilityCenter.shared.mode
        transport.setAnnouncement(Self.hello(me, mode: mode))
        visibilityRepublished += 1
        SuperDropExchanges.shared.refreshHiddenPauses()
    }

    /// How often the announcement was changed for a new mode (test state).
    private(set) var visibilityRepublished = 0

    /// The trust book changed: a computer that shows itself to trusted computers only appears or disappears, under the name stored for it (§16.3).
    func trustChanged() {
        applyRecords()
        SuperDropExchanges.shared.refreshHiddenPauses()
    }

    func stop() {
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
    private func found(_ records: [SuperDropFound]) {
        lastRecords = records
        applyRecords()
    }

    @ObservationIgnored private var lastRecords: [SuperDropFound] = []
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
        // the ones that left go first, so a place they free can go to a computer that was waiting for one (the map's cap)
        for id in book.peers.keys where !drawn.contains(id) {  // a computer that is now hidden (§16.2) leaves like one that is gone
            if book.remove(id) != .unchanged { changes += 1 }
        }
        for hello in hellos where book.upsert(hello) != .unchanged { changes += 1 }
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

    init(used: Bool = false, notificationsLineDismissed: Bool = false, backgroundLineDismissed: Bool = false) {
        self.used = used
        self.notificationsLineDismissed = notificationsLineDismissed
        self.backgroundLineDismissed = backgroundLineDismissed
    }

    /// A file written before NB3 has no `notificationsLineDismissed`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        used = (try? c.decodeIfPresent(Bool.self, forKey: .used)) ?? false
        notificationsLineDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .notificationsLineDismissed)) ?? false
        backgroundLineDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .backgroundLineDismissed)) ?? false
    }
}
