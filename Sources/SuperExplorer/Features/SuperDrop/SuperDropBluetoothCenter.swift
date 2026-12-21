import AppKit
import Foundation
import Network
import Observation
import Synchronization
import SuperExplorerCore

/// NB13 (rule book §20): Bluetooth finds and measures, it never carries a file and never names a computer. **Everything here starts only when the person turns the switch on**
/// (Settings ▸ Super Drop ▸ "Use Bluetooth to arrange the map", or the line under the map): until then no `CBCentralManager` / `CBPeripheralManager` exists, nothing is
/// scanned or advertised, and the counters in the test state stay 0. The login helper never touches any of this (NB15 is the background story).
///
/// What this class does: keeps this computer's signal key S (`signal.json`, app only), advertises the rotating token (§20.1–§20.3), resolves what it hears (a stranger is
/// counted, never drawn), runs the pair filters (§20.5) and the layout (§20.6–§20.8), exchanges `near` and tokens on signal lines (§20.4), and tells the map what to draw.
@MainActor
@Observable
final class SuperDropBluetoothCenter {
    static let shared = SuperDropBluetoothCenter()

    /// What is remembered (settings namespace `superdrop-bluetooth`). Off by default.
    struct Stored: Codable, Equatable {
        var enabled = false
        /// The line on the map that offers to turn Bluetooth on was dismissed.
        var offerDismissed = false
        /// The line on the map that offers "Arrange by distance" was dismissed.
        var arrangeOfferDismissed = false
        var arrangeByDistance = false
        /// The first two computers the person placed by hand after arranging went on (ID text, in the order placed).
        var anchors: [String] = []

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
            offerDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .offerDismissed)) ?? false
            arrangeOfferDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .arrangeOfferDismissed)) ?? false
            arrangeByDistance = (try? c.decodeIfPresent(Bool.self, forKey: .arrangeByDistance)) ?? false
            anchors = (try? c.decodeIfPresent([String].self, forKey: .anchors)) ?? []
        }
    }

    static let namespace = "superdrop-bluetooth"
    /// How long a computer heard by Bluetooth counts as "here now" (§20.9).
    static let hereSeconds = 60.0

    private(set) var stored: Stored
    var enabled: Bool { stored.enabled }
    var arrangeByDistance: Bool { stored.arrangeByDistance }

    // MARK: what the radio is doing

    /// How many Bluetooth objects were made, how many times advertising and scanning were started (test state: 0 for a person who never turned it on).
    private(set) var objectsCreated = 0
    private(set) var advertisementsStarted = 0
    private(set) var scansStarted = 0
    private(set) var radioState = SuperDropRadioState.unknown
    private(set) var advertisedHex: String?
    private(set) var listening = false
    private(set) var mapVisible = 0

    // MARK: what is known (drives the map)

    /// The computers heard by Bluetooth and resolved to a computer, with the distance when it is known (metres). Observed by the map.
    private(set) var distances: [SuperDropID: Double] = [:]
    /// Resolved computers heard in the last minute that are trusted (the map draws the ones it does not see on the network "On another network").
    private(set) var heardTrusted: Set<SuperDropID> = []
    /// ≥ 3 Bluetooth-seen computers, me included: the map offers "Arrange by distance".
    private(set) var seenCount = 0
    /// How many different advertisements nobody could resolve (never drawn, counted for the test state only).
    private(set) var strangerCount = 0

    @ObservationIgnored private var radio: (any SuperDropRadio)?
    @ObservationIgnored private let signalStore: SuperDropSignalStore
    @ObservationIgnored private var ranges = SuperDropRangeBook()
    @ObservationIgnored private var lastHeard: [String: Double] = [:]
    /// NB16 (§23.10): every signal heard, strangers too, by its 12-byte token (hex): the distances a "who is near" message carries. Never kept past a minute.
    @ObservationIgnored private var tokenRanges = SuperDropRangeBook()
    @ObservationIgnored private var tokenLast: [String: Double] = [:]
    @ObservationIgnored private var strangerTokens: Set<String> = []
    @ObservationIgnored private var resolved: [String: (id: String?, at: Double)] = [:]
    @ObservationIgnored private var told: [String: (epoch: UInt64, tokens: [String])] = [:]
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var lastLayout = 0.0
    @ObservationIgnored private var lastTick = 0.0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var advertisedEpoch: UInt64?
    @ObservationIgnored private var shownMetres: [String: SuperDropMetrePoint] = [:]
    @ObservationIgnored private var settledPlaces: [String: (metres: SuperDropMetrePoint, place: SuperDropPlacement)] = [:]
    @ObservationIgnored private(set) var layoutPlaces: [SuperDropID: SuperDropPlacement] = [:]
    @ObservationIgnored private var lastPull: [String: Double] = [:]
    @ObservationIgnored private var lastEpochPull: [String: UInt64] = [:]
    @ObservationIgnored private var lastNear: [String: Double] = [:]
    @ObservationIgnored private var lastNearSent: [String: [String: Double]] = [:]
    @ObservationIgnored private var inFlight: [String: SuperDropSignalSession] = [:]
    @ObservationIgnored private var handOvers: [String: [Double]] = [:]
    @ObservationIgnored private var unresolvedAt: Double?
    /// Moves the clock forward (e2e only: a test lets an epoch pass).
    @ObservationIgnored private(set) var clockOffset = 0.0
    // counters for the test state
    @ObservationIgnored private(set) var signalLinesOpened = 0
    @ObservationIgnored private(set) var signalLinesAnswered = 0
    @ObservationIgnored private(set) var nearsReceived = 0
    @ObservationIgnored private(set) var nearsSent = 0
    @ObservationIgnored private(set) var keysHandedOver = 0
    @ObservationIgnored private(set) var keysStored = 0
    @ObservationIgnored private(set) var withdrawals = 0
    @ObservationIgnored private(set) var layouts = 0
    @ObservationIgnored private(set) var layoutMoves = 0
    /// The last node moves (test state): who, from where to where, in metres from this Mac.
    @ObservationIgnored private var moveLog: [String] = []
    @ObservationIgnored private(set) var privacyOpened: String?

    private init() {
        stored = AppServices.shared.settings.get(Self.namespace, as: Stored.self, fallback: Stored())
        signalStore = SuperDropSignalStore(url: AppServices.shared.environment.userData.appendingPathComponent("superdrop/signal.json"))
        Self.shared_.withLock { $0.enabled = false }
    }

    // MARK: the snapshot the signal lines read (they run off the main thread)

    struct NearInfo: Sendable, Equatable {
        var metres: Double
        var samples: Int
        var everyone: Bool
    }

    struct Snapshot: Sendable {
        var enabled = false
        var ownKey: Data?
        var advertising = false
        var epoch: UInt64 = 0
        var tokens: [String] = []
        var near: [String: NearInfo] = [:]
        var lineStarts: [Double] = []
        var lastLineFrom: [String: Double] = [:]
    }

    nonisolated private static let shared_ = Mutex(Snapshot())

    // MARK: counters the radio calls

    func noteObjectMade() { objectsCreated += 1 }
    func noteAdvertisementStarted() { advertisementsStarted += 1 }
    func noteScanStarted() { scansStarted += 1 }

    // MARK: the clock (§20.1: epochs; e2e moves it)

    var now: Double { Date().timeIntervalSince1970 + clockOffset }
    var epoch: UInt64 { SuperDropSignal.epoch(of: now) }

    /// e2e only: let `seconds` pass for the epochs.
    func moveClock(by seconds: Double) {
        clockOffset += seconds
        Self.offset.withLock { $0 = clockOffset }
        tick(force: true)
    }

    // MARK: the switch

    /// The person turned Bluetooth on or off (Settings, the line under the map). Turning it on is the first moment macOS may ask.
    func setEnabled(_ on: Bool) {
        guard on != stored.enabled else { return }
        stored.enabled = on
        save()
        if on {
            SuperDropService.shared.start()
            stored.offerDismissed = true
            save()
        }
        reconcile()
        // NB15 (§22.1): the helper keeps watch when this AND the background switch are on; it learns of either within a second
        SuperDropReadyInBackground.shared.sync("bluetooth-switch")
        SuperDropReadyInBackground.shared.postSettingChanged()
    }

    func dismissOffer() {
        stored.offerDismissed = true
        save()
    }

    func dismissArrangeOffer() {
        stored.arrangeOfferDismissed = true
        save()
    }

    /// View ▸ Arrange Super Drop by Distance / the map's button / `superdrop.arrange-by-distance`.
    func setArrangeByDistance(_ on: Bool) {
        guard on != stored.arrangeByDistance else { return }
        stored.arrangeByDistance = on
        if on { stored.arrangeOfferDismissed = true } else { stored.anchors = []; shownMetres = [:]; settledPlaces = [:] }
        save()
        if on { dirty = true; lastLayout = 0 }
        applyLayout()
    }

    private func save() { try? AppServices.shared.settings.set(Self.namespace, stored) }

    /// Called by the service when it starts and whenever visibility or the switch changed: make or drop the radio, start or stop advertising and listening.
    func reconcile() {
        let service = SuperDropService.shared
        let wanted = stored.enabled && service.started
        if wanted, radio == nil {
            let made: any SuperDropRadio
            let environment = AppServices.shared.environment
            if environment.isE2E { made = SuperDropFolderRadio(environment: environment) } else { made = SuperDropCoreBluetoothRadio() }
            made.onHeard = { [weak self] advertisement, rssi in self?.heard(advertisement, rssi: rssi) }
            made.onState = { [weak self] state in
                self?.radioState = state
                self?.reconcile()
            }
            // NB16 (§23.7): the first frame of a link says what it is: 0x10 / 0x11 are passed-on messages, anything else is NB14's share channel as before
            (made as? any SuperDropLinkRadio)?.onIncomingLink = { link in SuperDropPassOnCenter.shared.incoming(link: link) }
            radio = made
            radioState = made.state
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !wanted, radio != nil {
            tearDown()
        }
        guard let radio else {
            Self.shared_.withLock { $0.enabled = false; $0.advertising = false; $0.ownKey = nil; $0.tokens = [] }
            return
        }
        let mode = SuperDropVisibilityCenter.shared.mode
        let advertise = radio.state == .ready && mode != .nobody
        if advertise {
            let key = signalStore.own()
            let e = epoch
            let bytes = SuperDropSignal.advertisement(key: key, epoch: e)
            let hex = SuperDropSignal.hex(bytes)
            if hex != advertisedHex {
                radio.setAdvertisement(bytes)
                advertisedHex = hex
                advertisedEpoch = e
            }
            let tokens = [SuperDropSignal.advertisedTokenHex(key: key, epoch: e), SuperDropSignal.advertisedTokenHex(key: key, epoch: e + 1)]
            Self.shared_.withLock { $0.enabled = true; $0.ownKey = key; $0.advertising = true; $0.epoch = e; $0.tokens = tokens }
        } else {
            if advertisedHex != nil { radio.setAdvertisement(nil) }
            advertisedHex = nil
            advertisedEpoch = nil
            Self.shared_.withLock { $0.enabled = true; $0.ownKey = stored.enabled ? signalStore.ownIfAny() : nil; $0.advertising = false; $0.tokens = [] }
        }
        let listen = radio.state == .ready && mapVisible > 0
        if listen != listening {
            radio.setListening(listen)
            listening = listen
        }
    }

    private func tearDown() {
        timer?.invalidate()
        timer = nil
        radio?.setAdvertisement(nil)
        radio?.setListening(false)
        radio?.stop()
        radio = nil
        advertisedHex = nil
        advertisedEpoch = nil
        listening = false
        radioState = .unknown
        for session in inFlight.values { session.cancel() }
        inFlight = [:]
        ranges = SuperDropRangeBook()
        lastHeard = [:]
        resolved = [:]
        told = [:]
        shownMetres = [:]
        settledPlaces = [:]
        distances = [:]
        heardTrusted = []
        seenCount = 0
        strangerTokens = []
        strangerCount = 0
        layoutPlaces = [:]
        Self.shared_.withLock { $0 = Snapshot() }
        SuperDropService.shared.bluetoothChanged()
    }

    /// The map came on screen / went away: scanning runs only while it is on screen (§20.1.5).
    func mapAppeared() {
        mapVisible += 1
        reconcile()
    }

    func mapDisappeared() {
        mapVisible = max(0, mapVisible - 1)
        reconcile()
    }

    /// The Privacy ▸ Bluetooth pane (a fixed address; recorded, not opened, under e2e).
    func openPrivacySettings() {
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
        privacyOpened = address
        if AppServices.shared.environment.isE2E { return }
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    /// The plain words under the switch when Bluetooth cannot be used (§20.1); nil while it works or is off.
    var problemText: String? {
        guard stored.enabled, radio != nil else { return nil }
        switch radioState {
        case .ready, .unknown: return nil
        case .off: return String(localized: "Bluetooth is turned off on this Mac, so Super Drop can’t measure distances. Turn it on in the menu bar or in System Settings.")
        case .unauthorized: return String(localized: "Super Explorer isn’t allowed to use Bluetooth. Allow it in System Settings ▸ Privacy & Security ▸ Bluetooth.")
        case .unsupported: return String(localized: "This Mac has no Bluetooth that Super Drop can use.")
        }
    }

    /// `true` when the problem is about the permission (the button opens the Privacy pane).
    var problemIsPermission: Bool { stored.enabled && radioState == .unauthorized }

    // MARK: hearing

    private func heard(_ advertisement: [UInt8], rssi: Int) {
        guard SuperDropSignal.isSignal(advertisement) else { return }
        let hex = SuperDropSignal.hex(advertisement)
        let t = now
        noteToken(advertisement, rssi: rssi, at: t)
        var who: String?
        if let known = resolved[hex], known.id != nil || t - known.at < 5 {
            who = known.id
        } else {
            who = resolve(advertisement)
            if resolved.count > 600 { resolved = [:] }
            resolved[hex] = (who, t)
        }
        if let who {
            ranges.add(speaker: who, rssi: rssi)
            lastHeard[who] = t
            dirty = true
        } else {
            if strangerTokens.count < 5000 { strangerTokens.insert(hex) }
            unresolvedAt = t
        }
    }

    // MARK: NB14: a link to a computer heard by Bluetooth (§21.1)

    /// §21.1: a share link is answered only while this Mac advertises: the switch is on AND NB9's visibility lets it be seen (not "Nobody").
    var sharingAllowed: Bool { stored.enabled && radio != nil && advertisedHex != nil }

    /// This radio can carry a link (the real one: GATT; the e2e one: the folder).
    var linkSupported: Bool { radio is any SuperDropLinkRadio }

    /// Open a link to the computer `id`, which this radio heard (its advertisement resolves to `id`); `nil` when there is none or it cannot be reached.
    func openLink(to id: SuperDropID, completion: @escaping @MainActor ((any SuperDropRadioLink)?) -> Void) {
        guard let radio = radio as? any SuperDropLinkRadio, radio.state == .ready else {
            completion(nil)
            return
        }
        linksOpened += 1
        radio.connect(where: { [weak self] advertisement in self?.resolve(advertisement) == id.string }, completion: completion)
    }

    @ObservationIgnored private(set) var linksOpened = 0

    // MARK: NB16 (§23): what the passing on needs from the radio

    private func noteToken(_ advertisement: [UInt8], rssi: Int, at t: Double) {
        let token = SuperDropSignal.hex(Array(advertisement.dropFirst(4).prefix(SuperDropPassOn.tokenBytes)))
        guard !ownTokenSet.contains(token) else { return }
        if tokenLast[token] == nil, tokenLast.count >= 64 { return }
        tokenRanges.add(speaker: token, rssi: rssi)
        tokenLast[token] = t
    }

    /// The tokens this computer advertises in the epochs around now (12 bytes, hex): a message addressed to one of them is for this Mac.
    var ownTokenSet: Set<String> {
        guard let key = signalStore.ownIfAny() else { return [] }
        let e = epoch
        return Set([e &- 1, e, e + 1].map { SuperDropSignal.advertisedTokenHex(key: key, epoch: $0) })
    }

    /// The token this computer advertises now (12 bytes), for the "reply" of a sealed question.
    var ownTokenNow: [UInt8]? {
        guard let key = signalStore.ownIfAny() else { return nil }
        return Array(SuperDropSignal.token(key: key, epoch: epoch).prefix(SuperDropPassOn.tokenBytes))
    }

    /// Every token heard in the last minute (hex), and the ones with a distance (metres).
    var heardTokens: Set<String> { Set(tokenLast.keys) }
    var measuredTokens: [(token: [UInt8], metres: Double)] {
        tokenRanges.heard.compactMap { token, filter in
            guard let d = filter.known, let bytes = SuperDropSignal.bytes(hex: token) else { return nil }
            return (bytes, d)
        }.sorted { $0.metres < $1.metres }
    }

    /// The window tokens of a computer this Mac holds the signal key of, for each epoch around now: how a far computer's token is recognised (§23.2).
    func windowTokens(of id: SuperDropID) -> Set<String> {
        guard let key = signalStore.held()[id.string] else { return [] }
        let e = epoch
        return Set([e &- 1, e, e + 1].map { SuperDropSignal.advertisedTokenHex(key: key, epoch: $0) })
    }

    /// The name of a computer for a token: the ID of the held key it belongs to (the same resolver as a direct advertisement), or nil.
    func resolve(token hex: String) -> String? {
        guard let bytes = SuperDropSignal.bytes(hex: hex) else { return nil }
        return resolve(SuperDropSignal.magic + bytes)
    }

    /// Open a link to whichever computer advertises `token` (12 bytes) right now; nil when none is in reach.
    func openLink(toToken token: [UInt8], completion: @escaping @MainActor ((any SuperDropRadioLink)?) -> Void) {
        guard let radio = radio as? any SuperDropLinkRadio, radio.state == .ready else {
            completion(nil)
            return
        }
        radio.connect(where: { advertisement in Array(advertisement.dropFirst(4).prefix(SuperDropPassOn.tokenBytes)) == token }, completion: completion)
    }

    /// NB16: the far computers changed: lay the map out again at the next tick.
    func farChanged() { dirty = true }

    /// Whether the radio can carry a link right now (the passing on needs one).
    var canLink: Bool { (radio as? any SuperDropLinkRadio)?.state == .ready }

    private func resolve(_ advertisement: [UInt8]) -> String? {
        if let id = SuperDropSignal.resolve(held: signalStore.held(), unix: now, heard: advertisement) { return id }
        let e = epoch
        var current: [String: [String]] = [:]
        for (id, entry) in told where entry.epoch + 1 >= e { current[id] = entry.tokens }
        return SuperDropSignal.resolve(told: current, heard: advertisement)
    }

    // MARK: the clock tick (once a second while the radio exists)

    private func tick(force: Bool = false) {
        guard radio != nil else { return }
        let t = now
        lastTick = t
        if epoch != advertisedEpoch { reconcile() }
        SuperDropReadyInBackground.shared.refreshIfOld()  // NB15: an app that runs for days keeps the helper's window fresh
        // the ones not heard for a minute are no longer "here"
        let live = Set(lastHeard.filter { t - $0.value < Self.hereSeconds }.keys)
        for gone in lastHeard.keys where !live.contains(gone) { lastHeard[gone] = nil; ranges.forget(speaker: gone) }
        for gone in tokenLast.keys where t - (tokenLast[gone] ?? 0) >= Self.hereSeconds { tokenLast[gone] = nil; tokenRanges.forget(speaker: gone) }
        let wasDirty = dirty
        if force || dirty || live.count != distances.count { refreshKnown(live: live) }
        if stored.arrangeByDistance, force || (wasDirty && t - lastLayout >= 2) { applyLayout() }
        pullIfDue(t)
        SuperDropPassOnCenter.shared.tick(bluetooth: self)  // NB16: who-is-near every 15 s, the far book's expiry
    }

    /// Distances and the "here now" sets, for the map, the offer and the signal lines' snapshot.
    private func refreshKnown(live: Set<String>) {
        dirty = false
        let service = SuperDropService.shared
        var map: [SuperDropID: Double] = [:]
        var near: [String: NearInfo] = [:]
        for (speaker, filter) in ranges.heard {
            guard let id = SuperDropID.parse(speaker), let d = filter.known else { continue }
            map[id] = d
            let everyone = service.peers.first { $0.id == id }?.hello.visibility == .everyone
            near[speaker] = NearInfo(metres: (d * 10).rounded() / 10, samples: filter.samples, everyone: everyone)
        }
        for (id, d) in seededNow {
            if let parsed = SuperDropID.parse(id), map[parsed] == nil, SuperDropTrust.shared.isTrusted(parsed) { map[parsed] = d }
        }
        if map != distances { distances = map }
        let trusted = Set(live.compactMap { SuperDropID.parse($0) }.filter { SuperDropTrust.shared.isTrusted($0) })
        if trusted != heardTrusted {
            heardTrusted = trusted
            service.bluetoothChanged()
        }
        let seen = map.keys.filter { id in service.peers.contains { $0.id == id } }.count + 1
        if seen != seenCount { seenCount = seen }
        strangerCount = strangerTokens.count
        Self.shared_.withLock { $0.near = near }
    }

    // MARK: the layout (§20.6–§20.8)

    /// The offer on the map: Bluetooth is on, arranging is not, at least three computers (me included) were seen by Bluetooth.
    var arrangeOfferShown: Bool { stored.enabled && !stored.arrangeByDistance && !stored.arrangeOfferDismissed && seenCount >= 3 }
    /// The line that offers to turn Bluetooth on: Super Drop is in use, Bluetooth is off and the person did not wave it away.
    var bluetoothOfferShown: Bool { !stored.enabled && !stored.offerDismissed && SuperDropService.shared.isInUse }

    private func applyLayout() {
        let service = SuperDropService.shared
        guard stored.arrangeByDistance, stored.enabled, let me = service.me else {
            if !layoutPlaces.isEmpty {
                layoutPlaces = [:]
                service.bluetoothChanged()
            }
            return
        }
        lastLayout = now
        layouts += 1
        let meText = me.id.string
        var pairs: [SuperDropPairKeyOf<String>: Double] = [:]
        for (key, d) in ranges.pairs(me: meText) { pairs[SuperDropPairKeyOf(key.a, key.b)] = d }
        for (id, d) in seededNow where pairs[SuperDropPairKeyOf(meText, id)] == nil { pairs[SuperDropPairKeyOf(meText, id)] = d }  // NB15: the helper's last distances
        let onMap = Set(service.peers.map(\.id.string))
        // NB16 (§23.10): the distances passed on count too, each step half as much as the one before; a token nobody here knows is a node that is not drawn ("tok:…")
        var scales: [SuperDropPairKeyOf<String>: Double] = [:]
        for edge in SuperDropPassOnCenter.shared.layoutEdges(me: meText, bluetooth: self) {
            let key = SuperDropPairKeyOf(edge.a, edge.b)
            if pairs[key] == nil { pairs[key] = edge.metres; if edge.factor < 1 { scales[key] = edge.factor } }
        }
        var ids = Set<String>()
        for key in pairs.keys {
            for x in [key.a, key.b] where x != meText && (onMap.contains(x) || x.hasPrefix("tok:")) { ids.insert(x) }
        }
        var anchors: [String: Double] = [:]
        for text in stored.anchors {
            if let peer = service.peers.first(where: { $0.id.string == text }), let place = peer.placement { anchors[text] = place.angle }
        }
        let wanted = SuperDropLayout.arrange(me: meText, ids: ids.sorted(), pairs: pairs, shown: shownMetres, anchors: anchors, edgeScales: scales)
        let next = SuperDropLayout.threshold(shown: shownMetres, new: wanted)
        for (id, point) in next where shownMetres[id] != point {
            layoutMoves += 1
            let from = shownMetres[id].map { String(format: "(%.1f,%.1f)", $0.x, $0.y) } ?? "new"
            moveLog.append("\(id.prefix(4)) \(from)->\(String(format: "(%.1f,%.1f)", point.x, point.y)) wanted:\(wanted.count) shown:\(shownMetres.count)")
            if moveLog.count > 12 { moveLog.removeFirst() }
        }
        shownMetres = next
        // one place per computer: only a computer whose point moved (past the threshold) or that is new is settled again, so nothing trembles
        let geometry = SuperDropArrangement(shrink: SuperDropMapProbe.shrink)
        var taken: [SuperDropPoint] = service.peers.compactMap { peer in peer.placement.map { geometry.point(of: $0) } }
        var places: [SuperDropID: SuperDropPlacement] = [:]
        var settled: [String: (metres: SuperDropMetrePoint, place: SuperDropPlacement)] = [:]
        for id in next.keys.sorted() {
            guard let point = next[id], let parsed = SuperDropID.parse(id) else { continue }
            let place: SuperDropPlacement
            if let before = settledPlaces[id], before.metres == point {
                place = before.place
            } else {
                let raw = SuperDropLayout.place(of: point)
                let wantedPlace = SuperDropPlacement(angle: raw.angle, distance: raw.distance)
                place = service.peers.first(where: { $0.id == parsed })?.placement ?? geometry.settle(wantedPlace, others: taken)
            }
            settled[id] = (point, place)
            taken.append(geometry.point(of: place))
            places[parsed] = place
        }
        settledPlaces = settled
        if places != layoutPlaces {
            layoutPlaces = places
            service.bluetoothChanged()
        }
    }

    /// The person placed a computer by hand: with arranging on, the first two become the anchors that turn the layout (§20.8).
    func handPlaced(_ id: SuperDropID) {
        guard stored.arrangeByDistance, stored.anchors.count < 2, !stored.anchors.contains(id.string) else {
            if stored.arrangeByDistance { dirty = true; lastLayout = 0 }
            return
        }
        stored.anchors.append(id.string)
        save()
        shownMetres = [:]  // the layout is turned to the anchors once, then kept
        settledPlaces = [:]
        dirty = true
        lastLayout = 0
        applyLayout()
    }

    /// Reset Arrangement clears the anchors (§20.9).
    func resetAnchors() {
        guard !stored.anchors.isEmpty else { return }
        stored.anchors = []
        save()
    }

    // MARK: the places of the others (the map asks)

    var layoutPlacesNow: [SuperDropID: SuperDropPlacement] { layoutPlaces }

    /// Distance text for VoiceOver: "about 3 metres away" (§20.9).
    func distanceWords(of id: SuperDropID) -> String? {
        guard stored.enabled, let d = distances[id] else { return nil }
        let metres = max(1, Int(d.rounded()))
        return metres == 1 ? String(localized: "about 1 metre away") : String(localized: "about \(metres) metres away")
    }

    // MARK: signal lines (§20.4)

    private func pullIfDue(_ t: Double) {
        let service = SuperDropService.shared
        guard let me = service.me, service.started, mapVisible > 0 else { return }
        let e = epoch
        for peer in service.peers where !peer.isOffline && service.endpoint(of: peer.id) != nil {
            let id = peer.id.string
            guard inFlight[id] == nil, t - (lastPull[id] ?? 0) >= 20 else { continue }
            guard SuperDropVisibilityGate.allows(SuperDropVisibilityCenter.currentMode, peer: peer.id, trust: SuperDropTrust.shared.book) || SuperDropTrust.shared.isTrusted(peer.id) else { continue }
            var due = false
            let trusted = SuperDropTrust.shared.isTrusted(peer.id)
            if let times = handOvers[id], let next = times.first, t >= next {
                handOvers[id] = Array(times.dropFirst())
                due = true
            }
            if lastEpochPull[id] != e, t - (lastPull[id] ?? 0) >= 1 + Double(abs(id.hashValue % 60)) { due = true }
            if let unresolvedAt, t - unresolvedAt < 5, t - (lastPull[id] ?? 0) >= (told[id] == nil ? 20 : 60) { due = true }
            if trusted, t - (lastNear[id] ?? 0) >= 30 { due = true }
            guard due else { continue }
            pull(peer, me: me, epoch: e, now: t)
        }
    }

    /// A signal line to `peer` (§20.4.2): its hello carries what this computer may say, the answer is read, the line ends within 5 s.
    func pull(_ peer: SuperDropPeer, me: SuperDropService.Me, epoch e: UInt64, now t: Double) {
        let id = peer.id.string
        guard inFlight[id] == nil, let endpoint = SuperDropService.shared.endpoint(of: peer.id) else { return }
        let trust = SuperDropTrust.shared.book
        let signal = Self.helloSignal(for: peer.id, trust: trust) ?? SuperDropHelloSignal()
        let near: SuperDropMessage? = trust.isTrusted(peer.id) ? nearMessage(for: id) : nil
        guard let session = SuperDropExchanges.shared.makeSignalSession(peer: peer.id, endpoint: endpoint, signal: signal, near: near) else { return }
        lastPull[id] = t
        lastEpochPull[id] = e
        lastNear[id] = t
        signalLinesOpened += 1
        if near != nil { nearsSent += 1 }
        if signal.key != nil { keysHandedOver += 1 }
        let peerID = peer.id
        session.onPeerSignal = { signal in Self.onMain { Self.shared.peerSignal(peerID, signal) } }
        session.onNear = { _, entries in Self.onMain { Self.shared.nearArrived(from: peerID, entries: entries) } }
        session.onEnd = { outcome in
            Self.onMain {
                let center = Self.shared
                center.inFlight[id] = nil
                if outcome == .pairingOnly { center.signalLinesAnswered += 1 }
            }
        }
        inFlight[id] = session
        session.start()
    }

    /// Right after a pairing both sides hand S over (§20.3.5): twice, because the other side may not have written its trust yet.
    func pairingFinished(with id: SuperDropID) {
        guard stored.enabled else { return }
        let t = now
        handOvers[id.string] = [t + 0.5, t + 4]
        lastPull[id.string] = 0
    }

    /// What a hello of this computer says to `peer` about Bluetooth (§20.3.5, §20.4.1), read off the main thread.
    nonisolated static func helloSignal(for peer: SuperDropID, trust: SuperDropTrustBook) -> SuperDropHelloSignal? {
        let snapshot = shared_.withLock { $0 }
        guard snapshot.enabled else { return nil }
        var out = SuperDropHelloSignal()
        if trust.isTrusted(peer), !trust.isBlocked(peer), let key = snapshot.ownKey { out.key = key }
        if snapshot.advertising, snapshot.tokens.count == 2, !trust.isBlocked(peer),
            SuperDropVisibilityGate.allows(SuperDropVisibilityCenter.currentMode, peer: peer, trust: trust)
        {
            out.epoch = snapshot.epoch
            out.tokens = snapshot.tokens
        }
        return out.isEmpty ? nil : out
    }

    private func nearMessage(for peer: String) -> SuperDropMessage? {
        let entries = Self.nearEntries(for: peer)
        return .near(epoch: epoch, entries: entries)
    }

    nonisolated static func nearEntries(for peer: String) -> [SuperDropNearEntry] {
        let snapshot = shared_.withLock { $0 }
        var out: [SuperDropNearEntry] = []
        for (id, info) in snapshot.near.sorted(by: { $0.key < $1.key }) where id == peer || info.everyone {
            guard out.count < SuperDropNearEntry.maxEntries else { break }
            out.append(SuperDropNearEntry(id: id, metres: min(40, max(0.1, info.metres)), samples: min(65535, max(1, info.samples))))
        }
        return out
    }

    /// The other computer's hello told something (on the main actor): its key if I trust it (§20.3.5), its tokens (§20.4.1).
    func peerSignal(_ peer: SuperDropID, _ signal: SuperDropHelloSignal) {
        guard stored.enabled else { return }
        let trust = SuperDropTrust.shared.book
        if let key = signal.key, trust.isTrusted(peer), !trust.isBlocked(peer) {
            let isNew = signalStore.held()[peer.string] != key
            signalStore.setHeld(id: peer.string, key: key)
            keysStored += 1
            if isNew { SuperDropReadyInBackground.shared.sync("key-held") }  // NB15: the helper's window holds this computer's tokens from now on
            resolved = resolved.filter { $0.value.id != nil }
        }
        if let e = signal.epoch, signal.tokens.count == 2, !trust.isBlocked(peer) {
            if told.count < 400 || told[peer.string] != nil {
                told[peer.string] = (e, signal.tokens)
                resolved = resolved.filter { $0.value.id != nil }
            }
        }
    }

    /// A `near` of a trusted computer (§20.4.3): its entries are used for the pairs "that computer ↔ the computer named".
    func nearArrived(from peer: SuperDropID, entries: [SuperDropNearEntry]) {
        guard stored.enabled, SuperDropTrust.shared.isTrusted(peer), let me = SuperDropService.shared.me else { return }
        nearsReceived += 1
        let onMap = Set(SuperDropService.shared.peers.map(\.id.string))
        for entry in entries {
            if entry.id == me.id.string || onMap.contains(entry.id) {
                ranges.tell(from: peer.string, to: entry.id, metres: entry.metres, samples: entry.samples)
            }
        }
        dirty = true
    }

    /// A trusted computer's `near` arrived on a line this computer answered: the entries are taken and this computer's own `near` is the reply (nil = none).
    nonisolated static func answerNear(from peer: SuperDropID, entries: [SuperDropNearEntry], trust: SuperDropTrustStore) -> SuperDropMessage? {
        let book = trust.book()
        guard shared_.withLock({ $0.enabled }), book.isTrusted(peer), !book.isBlocked(peer) else { return nil }
        onMain { SuperDropBluetoothCenter.shared.nearArrived(from: peer, entries: entries) }
        let epoch = SuperDropSignal.epoch(of: Date().timeIntervalSince1970 + offset.withLock { $0 })
        return .near(epoch: epoch, entries: nearEntries(for: peer.string))
    }

    /// The clock offset for off-main readers (only an e2e command ever changes it).
    nonisolated private static let offset = Mutex(0.0)

    /// Is a signal line from `peer` taken now (§20.4: ≤ 4 at once, one per peer per 20 s, a computer that may not see this one gets `busy`)?
    nonisolated static func admitSignalLine(from peer: SuperDropID, trust: SuperDropTrustStore) -> SuperDropReceiverSession.Verdict {
        let book = trust.book()
        if book.isBlocked(peer) { return .blocked }
        let mode = SuperDropVisibilityCenter.currentMode
        return shared_.withLock { snapshot in
            guard snapshot.enabled, SuperDropVisibilityGate.allows(mode, peer: peer, trust: book) else { return .busy }
            let t = Date().timeIntervalSince1970
            snapshot.lineStarts = snapshot.lineStarts.filter { t - $0 < SuperDropReceiverSession.signalSeconds }
            if snapshot.lineStarts.count >= 4 { return .busy }
            if let last = snapshot.lastLineFrom[peer.string], t - last < 20 { return .busy }
            if snapshot.lastLineFrom.count > 500 { snapshot.lastLineFrom = snapshot.lastLineFrom.filter { t - $0.value < 20 } }
            snapshot.lineStarts.append(t)
            snapshot.lastLineFrom[peer.string] = t
            return .show
        }
    }

    // MARK: trust changed (§20.3.6)

    /// The trust book changed: the key held for a computer that is not trusted any more is deleted; when one stopped being trusted (or was blocked),
    /// this computer makes a new S and hands it to the ones it still trusts. Returns nothing; the lines go out at the next tick.
    func trustChanged() {
        // NB15 (§22.2): a computer stopped being trusted or was blocked: its row is gone from the helper's window within a second (the new S comes with it)
        defer { SuperDropReadyInBackground.shared.sync("trust") }
        let book = SuperDropTrust.shared.book
        let trustedNow = Set(book.trusted.map(\.id.string))
        let held = signalStore.held()
        var lost = false
        for id in held.keys where !trustedNow.contains(id) || (SuperDropID.parse(id).map { book.isBlocked($0) } ?? false) {
            signalStore.forget(id: id)
            lost = true
            resolved = resolved.filter { $0.value.id != id }
            lastHeard[id] = nil
            ranges.forget(speaker: id)
        }
        let before = knownTrusted
        knownTrusted = trustedNow
        let removed = !before.subtracting(trustedNow).isEmpty
        guard stored.enabled || signalStore.ownIfAny() != nil else { return }
        if removed || lost {
            // the old S resolves nothing of this computer's next advertisements
            if signalStore.ownIfAny() != nil {
                signalStore.rotateOwn()
                withdrawals += 1
            }
            let t = now
            for id in trustedNow { handOvers[id] = [t + 0.2]; lastPull[id] = 0 }
            reconcile()
        }
        dirty = true
    }

    @ObservationIgnored private var knownTrusted: Set<String> = Set(SuperDropTrust.shared.book.trusted.map(\.id.string))

    // MARK: NB15: what the login helper may use while the app is closed

    /// The Bluetooth switch (Settings, the line under the map).
    var isEnabled: Bool { stored.enabled }

    /// The raw material of the helper's signal window: this computer's S and the keys held for trusted computers. Only while the switch is on.
    /// **It goes to one place: `SuperDropSignalWindow.make`, which turns it into derived tokens. S and the keys never leave this file.**
    func windowMaterial() -> (own: Data, held: [String: Data])? {
        stored.enabled ? (signalStore.own(), signalStore.held()) : nil
    }

    /// Quitting: the radio stops BEFORE the locks are released, so the helper and the app never use it at the same time (§22.6).
    func shutDownForHandOver() {
        guard radio != nil else { return }
        tearDown()
        Self.shared_.withLock { $0.advertising = false; $0.tokens = [] }
    }

    /// NB15 (§22.5): where the helper last measured trusted computers. They stand in for the first seconds, until this app's own radio has heard them.
    @ObservationIgnored private var seeded: [String: Double] = [:]
    @ObservationIgnored private var seededUntil: Double = 0
    @ObservationIgnored private(set) var seededCount = 0

    func seed(distances: [String: Double]) {
        guard stored.enabled, !distances.isEmpty else { return }
        seeded = distances
        seededCount = distances.count
        seededUntil = now + Self.hereSeconds
        dirty = true
        lastLayout = 0
    }

    private var seededNow: [String: Double] {
        guard now < seededUntil else { return [:] }
        return seeded.filter { ranges.heard[$0.key]?.known == nil }
    }

    // MARK: test state

    var testState: [String: Any] {
        let service = SuperDropService.shared
        var places: [String: Any] = [:]
        for (id, place) in layoutPlaces { places[id.string] = ["angle": place.angle, "distance": place.distance] }
        var known: [[String: Any]] = []
        for (id, d) in distances.sorted(by: { $0.key.string < $1.key.string }) {
            known.append(["id": id.string, "shortID": id.shortString, "metres": (d * 100).rounded() / 100, "words": distanceWords(of: id) ?? ""])
        }
        var rangesState: [String: Any] = [:]
        for (speaker, filter) in ranges.heard { rangesState[speaker] = ["samples": filter.samples, "known": filter.known as Any? ?? NSNull()] }
        return [
            "enabled": stored.enabled, "arrange": stored.arrangeByDistance, "objectsCreated": objectsCreated, "advertisementsStarted": advertisementsStarted,
            "scansStarted": scansStarted, "radio": radioState.rawValue, "advertising": advertisedHex != nil, "advertisedHex": advertisedHex ?? "",
            "advertisedEpoch": advertisedEpoch.map { Int($0) } ?? -1, "listening": listening, "mapVisible": mapVisible, "epoch": Int(epoch), "clockOffset": clockOffset,
            "known": known, "ranges": rangesState, "strangers": strangerCount, "heardTrusted": heardTrusted.map(\.string).sorted(), "seen": seenCount,
            "offerShown": arrangeOfferShown, "bluetoothOfferShown": bluetoothOfferShown, "offerDismissed": stored.offerDismissed,
            "anchors": stored.anchors, "layoutPlaces": places, "layouts": layouts, "layoutMoves": layoutMoves, "moveLog": moveLog, "held": signalStore.held().keys.sorted(),
            "hasOwnKey": signalStore.ownIfAny() != nil, "told": told.keys.sorted(), "signalLinesOpened": signalLinesOpened, "signalLinesAnswered": signalLinesAnswered,
            "seededFromHelper": seededCount, "nearsReceived": nearsReceived, "nearsSent": nearsSent, "keysHandedOver": keysHandedOver, "keysStored": keysStored, "withdrawals": withdrawals,
            "linkSupported": linkSupported, "linksOpened": linksOpened, "privacyOpened": privacyOpened ?? "", "problem": problemText ?? "", "peers": service.peers.count,
        ]
    }

    /// e2e only: the own S rotated how many times is visible through `advertisedHex` changing; this reads the first 8 hex digits of the token for a test (never S).
    nonisolated private static func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }
}

// MARK: installing the hooks on the exchange sessions

extension SuperDropBluetoothCenter {
    /// The receiving side of a line: this computer's Bluetooth members in its hello, what the other's hello says, a signal line (§20.4) and `near`.
    nonisolated static func install(on session: SuperDropReceiverSession, trust: SuperDropTrustStore) {
        session.signalHello = { peer in helloSignal(for: peer, trust: trust.book()) }
        session.onPeerSignal = { peer, signal in
            guard !signal.isEmpty || !signal.tokens.isEmpty else { return }
            onMain { shared.peerSignal(peer, signal) }
        }
        session.onSignalLine = { peer in admitSignalLine(from: peer, trust: trust) }
        session.onNear = { peer, _, entries in answerNear(from: peer, entries: entries, trust: trust) }
    }

    /// The sending side: its hello carries the same members; what the other says is taken the same way.
    nonisolated static func install(on session: SuperDropSenderSession, trust: SuperDropTrustStore) {
        session.signalHello = { peer in helloSignal(for: peer, trust: trust.book()) }
        session.onPeerSignal = { peer, signal in onMain { shared.peerSignal(peer, signal) } }
    }
}
