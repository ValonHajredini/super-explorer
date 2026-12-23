import Foundation
import Network

/// How the hello reaches other computers and theirs reach us. Two implementations: Bonjour (the real one, rule book §1) and, under
/// `SE_E2E=1` with `SE_SUPERDROP_NETWORK_DIR`, a shared folder — so a test never raises the Local Network question. Both hand the
/// SAME TXT bytes to the same Core decoder (`SuperDropHello.decode`).
@MainActor
public protocol SuperDropTransport: AnyObject {
    /// "bonjour" | "directory" | "none" — what `features.superdrop.transport` says.
    var name: String { get }
    /// Announce `hello` and keep telling `onResults` the services that are there now (the whole set, each time). The port announced is
    /// the one of a TLS listener made from `parameters()`; every connection it takes comes to `onConnection` (NB2, rule book §8).
    func start(
        hello: SuperDropHello, announcing: Bool, parameters: @escaping @MainActor () -> NWParameters,
        onConnection: @escaping @MainActor (NWConnection) -> Void, onResults: @escaping @MainActor ([SuperDropFound]) -> Void,
        onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void)
    /// NB9 (rule book §16): change what is announced while running. `nil` = announce nothing (the line stays up and the search goes on, so sending still works);
    /// a hello = announce that one now (a changed hello replaces the old one within a second). Lines that are open are not touched.
    func setAnnouncement(_ hello: SuperDropHello?)
    func stop()
    /// The port the line listens on (once it is ready).
    var listeningPort: UInt16? { get }
}

extension SuperDropTransport {
    /// The usual start: announce `hello`.
    public func start(
        hello: SuperDropHello, parameters: @escaping @MainActor () -> NWParameters, onConnection: @escaping @MainActor (NWConnection) -> Void,
        onResults: @escaping @MainActor ([SuperDropFound]) -> Void, onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void
    ) {
        start(hello: hello, announcing: true, parameters: parameters, onConnection: onConnection, onResults: onResults, onStatus: onStatus)
    }
}

/// One Super Drop service the network shows: its TXT record as it came and where to connect (a Bonjour service endpoint, or loopback
/// host and port in a test).
public struct SuperDropFound: Equatable {
    public var txt: Data
    public var endpoint: NWEndpoint?
    /// NB8 (§15.1): the roads this computer was seen on (a Bonjour result lists its interfaces; the e2e folder lists the roads a test declared). Empty = not known.
    public var roads: [SuperDropRoadEndpoint]
    public init(txt: Data, endpoint: NWEndpoint?, roads: [SuperDropRoadEndpoint] = []) {
        self.txt = txt
        self.endpoint = endpoint
        self.roads = roads
    }
}

public struct SuperDropTransportStatus: Equatable {
    public var advertising = false
    public var browsing = false
    /// A sentence for the log / test state when something is wrong (the Local Network answer was no, the port could not open).
    public var problem: String?
    /// NB12 (§19.1.2): the system said "policy denied" to the listener or the browser: the person has not allowed this app on the local network.
    public var localNetworkRefused = false
    public init(advertising: Bool = false, browsing: Bool = false, problem: String? = nil, localNetworkRefused: Bool = false) {
        self.advertising = advertising
        self.browsing = browsing
        self.problem = problem
        self.localNetworkRefused = localNetworkRefused
    }
}

// MARK: Bonjour

/// `_sxnearby._tcp` on `local.`: an `NWListener` that advertises the service with the TXT record, and an `NWBrowser` that finds the others.
/// `includePeerToPeer` stays off: no AWDL, only the network the computer is on (rule book §1.5).
///
/// Lifecycle: `stop()` cancels both and every retry. A listener or browser that **fails** is cancelled and made again after 2 s, 4 s, 8 s …
/// (at most 30 s) until it is ready; one that is **waiting** (no network yet, Local Network not allowed yet) is left to the system, which
/// moves it on by itself when the network is back or System Settings says yes. A path change (Wi-Fi to cable) is the system's too: the
/// service is announced again on the new interfaces without us. What went wrong is in `status.problem` in plain words
/// (`SuperDropNetworkProblem`) and is cleared when the part that had it is ready.
@MainActor
public final class SuperDropBonjourTransport: SuperDropTransport {
    public let name = "bonjour"
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var hello: SuperDropHello?
    /// NB9: false = the line stays up but nothing is announced (no Bonjour service).
    private var announcing = true
    private var running = false
    private var advertising = false
    private var browsing = false
    private var listenerProblem: String?
    private var browserProblem: String?
    private var listenerRefused = false
    private var browserRefused = false
    private var listenerFailures = 0
    private var browserFailures = 0
    private var listenerRetry: Task<Void, Never>?
    private var browserRetry: Task<Void, Never>?
    private var onStatus: (@MainActor (SuperDropTransportStatus) -> Void)?
    private var onResults: (@MainActor ([SuperDropFound]) -> Void)?
    private var makeParameters: (@MainActor () -> NWParameters)?
    private var onConnection: (@MainActor (NWConnection) -> Void)?
    /// NB12 (rule book §19.3): the port the line tries first, so the same address works every day; when it is taken any free port is used.
    private let preferredPort: UInt16?
    private var usePreferred = true
    public init(preferredPort: UInt16? = UInt16(SuperDropTypedAddress.defaultPort)) { self.preferredPort = preferredPort }
    public var listeningPort: UInt16? { listener?.port?.rawValue }

    public func start(
        hello: SuperDropHello, announcing: Bool, parameters: @escaping @MainActor () -> NWParameters,
        onConnection: @escaping @MainActor (NWConnection) -> Void, onResults: @escaping @MainActor ([SuperDropFound]) -> Void,
        onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void
    ) {
        self.hello = hello
        self.announcing = announcing
        self.makeParameters = parameters
        self.onConnection = onConnection
        self.onResults = onResults
        self.onStatus = onStatus
        running = true
        startListener()
        startBrowser()
    }

    /// A new hello (or none) is a new listener: the Bonjour service of a running listener is not changed in place. Connections already taken stay up.
    public func setAnnouncement(_ new: SuperDropHello?) {
        guard running else { return }
        if let new { hello = new }
        let wasAnnouncing = announcing
        announcing = new != nil
        if wasAnnouncing == announcing, new == nil { return }
        if announcing && !wasAnnouncing { usePreferred = true }
        listenerRetry?.cancel()
        listenerRetry = nil
        listener?.cancel()
        listener = nil
        advertising = false
        listenerFailures = 0
        startListener()
        publish()
    }

    public func stop() {
        running = false
        listenerRetry?.cancel()
        browserRetry?.cancel()
        listenerRetry = nil
        browserRetry = nil
        listener?.cancel()
        browser?.cancel()
        listener = nil
        browser = nil
        advertising = false
        browsing = false
        listenerProblem = nil
        browserProblem = nil
        listenerRefused = false
        browserRefused = false
        publish()
    }

    private func publish() {
        onStatus?(SuperDropTransportStatus(advertising: advertising, browsing: browsing, problem: listenerProblem ?? browserProblem, localNetworkRefused: listenerRefused || browserRefused))
    }

    private static func network(_ error: NWError) -> SuperDropNetworkError {
        switch error {
        case .dns(let code): .dns(Int32(code))
        case .posix(let code): .posix(code.rawValue)
        default: .other
        }
    }

    private static func delay(afterFailures count: Int) -> Duration { .seconds(min(30, 2 << min(count, 4))) }

    // MARK: announcing

    private func startListener() {
        guard running, listener == nil, let hello else { return }
        do {
            guard let makeParameters else { return }
            let parameters = makeParameters()
            parameters.includePeerToPeer = false
            let listener: NWListener
            // §19.3: the fixed port is for a computer that shows itself (an address typed for it works); a computer that is "Nobody" here answers nobody and has no reason to be found at a known port
            if announcing, usePreferred, let preferredPort, let port = NWEndpoint.Port(rawValue: preferredPort) {
                listener = try NWListener(using: parameters, on: port)
            } else {
                listener = try NWListener(using: parameters)
            }
            if announcing {
                listener.service = NWListener.Service(
                    name: hello.id.instanceName, type: SuperDropHello.serviceType, domain: SuperDropHello.domain,
                    txtRecord: NWTXTRecord(hello.txtData()))
            }
            // NB2: whoever connects gets the TLS handshake (rule book §8); the session decides what happens next
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    if let self, self.running { self.onConnection?(connection) } else { connection.cancel() }
                }
            }
            let identity = ObjectIdentifier(listener)
            listener.stateUpdateHandler = { [weak self] state in
                // the system calls this on the main queue; hop through the main actor like every other handler
                Task { @MainActor [weak self] in self?.listenerState(state, of: identity) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            if announcing, usePreferred, preferredPort != nil {
                // the stable port could not be taken: any port, at once (the address then shows its port)
                usePreferred = false
                startListener()
                return
            }
            listenerProblem = SuperDropNetworkProblem.sentence(.other, activity: .announcing)
            publish()
            scheduleListenerRetry()
        }
    }

    private func listenerState(_ state: NWListener.State, of identity: ObjectIdentifier) {
        // news from a listener that has been replaced or stopped is old news
        guard running, let current = listener, ObjectIdentifier(current) == identity else { return }
        switch state {
        case .ready:
            advertising = true
            listenerProblem = nil
            listenerRefused = false
            listenerFailures = 0
        case .waiting(let error):
            advertising = false
            listenerRefused = SuperDropNetworkProblem.isLocalNetworkRefused(Self.network(error))
            listenerProblem = SuperDropNetworkProblem.sentence(Self.network(error), activity: .announcing)
        case .failed(let error):
            advertising = false
            current.cancel()
            listener = nil
            if announcing, usePreferred, preferredPort != nil, case .posix(let code) = error, code == .EADDRINUSE {
                usePreferred = false
                startListener()
                return
            }
            listenerRefused = SuperDropNetworkProblem.isLocalNetworkRefused(Self.network(error))
            listenerProblem = SuperDropNetworkProblem.sentence(Self.network(error), activity: .announcing)
            scheduleListenerRetry()
        case .cancelled:
            advertising = false
        default:
            return
        }
        publish()
    }

    private func scheduleListenerRetry() {
        guard running else { return }
        let wait = Self.delay(afterFailures: listenerFailures)
        listenerFailures += 1
        listenerRetry?.cancel()
        listenerRetry = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.startListener()
        }
    }

    // MARK: searching

    private func startBrowser() {
        guard running, browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: SuperDropHello.serviceType, domain: SuperDropHello.domain), using: parameters)
        let identity = ObjectIdentifier(browser)
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in self?.browserState(state, of: identity) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            // `NWTXTRecord.data` is the record's wire form as it came (measured: duplicates, order and case are kept), which is what the
            // Core decoder reads — never `.dictionary`, which would let the LAST of a repeated key win where the rule book says the first
            var records: [SuperDropFound] = []
            for result in results {
                if case .bonjour(let txt) = result.metadata {
                    // the interfaces the service was seen on tell the roads (§15.1): the system's own word for each, never a guess
                    let roads = result.interfaces.map { SuperDropRoadEndpoint(kind: SuperDropRoadKind($0.type), interface: $0, endpoint: result.endpoint) }
                    records.append(SuperDropFound(txt: txt.data, endpoint: result.endpoint, roads: roads))
                }
            }
            Task { @MainActor [weak self] in
                // a browser that was replaced or stopped has nothing to say
                guard let self, self.running, self.browser != nil else { return }
                self.onResults?(records)
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func browserState(_ state: NWBrowser.State, of identity: ObjectIdentifier) {
        guard running, let current = browser, ObjectIdentifier(current) == identity else { return }
        switch state {
        case .ready:
            browsing = true
            browserProblem = nil
            browserRefused = false
            browserFailures = 0
        case .waiting(let error):
            browsing = false
            browserRefused = SuperDropNetworkProblem.isLocalNetworkRefused(Self.network(error))
            browserProblem = SuperDropNetworkProblem.sentence(Self.network(error), activity: .searching)
        case .failed(let error):
            browsing = false
            browserRefused = SuperDropNetworkProblem.isLocalNetworkRefused(Self.network(error))
            browserProblem = SuperDropNetworkProblem.sentence(Self.network(error), activity: .searching)
            current.cancel()
            browser = nil
            scheduleBrowserRetry()
        case .cancelled:
            browsing = false
        default:
            return
        }
        publish()
    }

    private func scheduleBrowserRetry() {
        guard running else { return }
        let wait = Self.delay(afterFailures: browserFailures)
        browserFailures += 1
        browserRetry?.cancel()
        browserRetry = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.startBrowser()
        }
    }
}

// MARK: shared folder (e2e)

/// `<folder>/<id>.json` = `{"txt": <base64 of the TXT wire form>, "port": n, "pid": n}`. Every app writes its own file and removes it
/// when it quits; it reads the others' by watching the folder (FSEvents) plus a one-second look that also drops files whose process is
/// gone (a killed app leaves its file behind). Only under `SE_E2E=1`.
@MainActor
public final class SuperDropDirectoryTransport: SuperDropTransport {
    public let name = "directory"
    private let folder: URL
    private var file: URL?
    private let watch: (@MainActor (URL, @escaping @MainActor () -> Void) -> (@MainActor () -> Void))?
    private var stopWatching: (@MainActor () -> Void)?
    private let pollSeconds: Double
    private var timer: Timer?
    private var onResults: (@MainActor ([SuperDropFound]) -> Void)?
    private var last: [SuperDropFound] = []
    private var listener: NWListener?
    private var hello: SuperDropHello?
    private var announcing = true
    private var onStatus: (@MainActor (SuperDropTransportStatus) -> Void)?
    private var onConnection: (@MainActor (NWConnection) -> Void)?
    private var running = false
    /// NB12: only with `SE_SUPERDROP_DEFAULT_PORT` (a test of "the stable port"); otherwise any port, as before.
    private let preferredPort: UInt16?
    public var listeningPort: UInt16? { listener?.port?.rawValue }

    /// `watch` (the app passes its FSEvents watcher) says at once when the folder changes; the poll every `pollSeconds` is the fallback and
    /// also drops the files of processes that are gone. It returns what stops the watching.
    public init(
        folder: URL, pollSeconds: Double = 1, roads: [SuperDropRoadKind] = [], preferredPort: UInt16? = nil,
        watch: (@MainActor (URL, @escaping @MainActor () -> Void) -> (@MainActor () -> Void))? = nil
    ) {
        self.folder = folder
        self.pollSeconds = pollSeconds
        self.initialRoads = roads
        self.preferredPort = preferredPort
        self.watch = watch
    }

    private struct Record: Codable {
        var txt: Data
        var port: Int
        var pid: Int32
        /// NB8 (e2e only): the roads this computer declares, each a listener of its own (`kind`: cable | wifi | other).
        var roads: [RoadRecord]?
    }
    private struct RoadRecord: Codable {
        var kind: String
        var port: Int
    }

    /// NB8 (e2e only): the roads this computer declares, with the listener of each.
    private var roadListeners: [SuperDropRoadKind: NWListener] = [:]
    private var makeParameters: (@MainActor () -> NWParameters)?
    public var declaredRoads: [SuperDropRoadKind] { roadListeners.keys.sorted() }
    private let initialRoads: [SuperDropRoadKind]

    /// Plug a road in (e2e `superdrop.test.add-road`): a listener of its own, announced in this computer's file.
    public func addRoad(_ kind: SuperDropRoadKind) {
        guard running, roadListeners[kind] == nil, let makeParameters, let listener = try? NWListener(using: makeParameters(), on: .any) else { return }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                if let self, self.running { self.onConnection?(connection) } else { connection.cancel() }
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                if case .ready = state { self?.announce(problem: nil) }
            }
        }
        roadListeners[kind] = listener
        listener.start(queue: .main)
    }

    /// Pull a road out (e2e `superdrop.test.remove-road`): its listener goes, its line breaks, the file no longer lists it.
    public func removeRoad(_ kind: SuperDropRoadKind) {
        guard let listener = roadListeners.removeValue(forKey: kind) else { return }
        listener.cancel()
        announce(problem: nil)
    }

    /// A new hello rewrites this computer's file; none removes it (the line stays up).
    public func setAnnouncement(_ new: SuperDropHello?) {
        guard running else { return }
        if let new { hello = new }
        announcing = new != nil
        announce(problem: nil)
    }

    public func start(
        hello: SuperDropHello, announcing: Bool, parameters: @escaping @MainActor () -> NWParameters,
        onConnection: @escaping @MainActor (NWConnection) -> Void, onResults: @escaping @MainActor ([SuperDropFound]) -> Void,
        onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void
    ) {
        self.onResults = onResults
        self.announcing = announcing
        self.hello = hello
        self.onStatus = onStatus
        self.onConnection = onConnection
        self.makeParameters = parameters
        running = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent(hello.id.compact + ".json")
        // the real line: a TLS listener on a port of its own, found through the file instead of Bonjour
        do {
            let wanted = preferredPort.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
            let listener = try NWListener(using: parameters(), on: wanted)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    if let self, self.running { self.onConnection?(connection) } else { connection.cancel() }
                }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, running else { return }
                    switch state {
                    case .ready: announce(problem: nil)
                    case .failed(let error): announce(problem: "The line could not open: \(error)")
                    default: break
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            announce(problem: "The line could not open: \(error)")
        }
        for kind in initialRoads { addRoad(kind) }
        stopWatching = watch?(folder) { [weak self] in self?.read() }
        timer = Timer.scheduledTimer(withTimeInterval: pollSeconds, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.read() } }
        read()
    }

    /// Write this computer's file: its TXT and the port of its listener.
    private func announce(problem: String?) {
        guard let hello, let file else { return }
        guard announcing else {
            // NB9 "Nobody": no file, so nobody finds this computer; the search goes on
            try? FileManager.default.removeItem(at: file)
            onStatus?(SuperDropTransportStatus(advertising: false, browsing: true, problem: nil))
            return
        }
        var roads: [RoadRecord]?
        if !roadListeners.isEmpty {
            roads = roadListeners.sorted { $0.key < $1.key }.compactMap { kind, listener in listener.port.map { RoadRecord(kind: kind.token, port: Int($0.rawValue)) } }
        }
        let record = Record(txt: hello.txtData(), port: Int(listeningPort ?? 0), pid: ProcessInfo.processInfo.processIdentifier, roads: roads)
        if let problem {
            onStatus?(SuperDropTransportStatus(advertising: false, browsing: true, problem: problem))
            return
        }
        do {
            try JSONEncoder().encode(record).write(to: file, options: .atomic)
            onStatus?(SuperDropTransportStatus(advertising: true, browsing: true, problem: nil))
        } catch {
            onStatus?(SuperDropTransportStatus(advertising: false, browsing: true, problem: "The announcement could not be written: \(error)"))
        }
    }

    public func stop() {
        running = false
        listener?.cancel()
        listener = nil
        for (_, road) in roadListeners { road.cancel() }
        roadListeners = [:]
        stopWatching?()
        stopWatching = nil
        timer?.invalidate()
        timer = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        last = []
    }

    private func read() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var records: [SuperDropFound] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(Record.self, from: data) else { continue }
            // a killed app leaves its file: its process says whether it is still there
            if record.pid > 0, kill(record.pid, 0) != 0, errno == ESRCH { continue }
            // a record with a port is a computer to connect to (on this machine); one without is only seen
            let endpoint = record.port > 0 ? NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(truncatingIfNeeded: record.port)) ?? .any) : nil
            let roads: [SuperDropRoadEndpoint] = (record.roads ?? []).compactMap { road in
                guard let kind = SuperDropRoadKind(token: road.kind), road.port > 0 else { return nil }
                let port = NWEndpoint.Port(rawValue: UInt16(truncatingIfNeeded: road.port)) ?? .any
                return SuperDropRoadEndpoint(kind: kind, interface: nil, endpoint: .hostPort(host: "127.0.0.1", port: port))
            }
            records.append(SuperDropFound(txt: record.txt, endpoint: endpoint, roads: roads))
        }
        guard records != last else { return }
        last = records
        onResults?(records)
    }
}

/// Under e2e with no shared folder and no `SE_E2E_REAL_BONJOUR`: nothing is announced and nothing is looked for.
@MainActor
public final class SuperDropSilentTransport: SuperDropTransport {
    public let name = "none"
    public init() {}
    public var listeningPort: UInt16? { nil }
    public func start(
        hello: SuperDropHello, announcing: Bool, parameters: @escaping @MainActor () -> NWParameters,
        onConnection: @escaping @MainActor (NWConnection) -> Void, onResults: @escaping @MainActor ([SuperDropFound]) -> Void,
        onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void
    ) {
        onResults([])
        onStatus(SuperDropTransportStatus())
    }
    public func setAnnouncement(_ hello: SuperDropHello?) {}
    public func stop() {}
}
