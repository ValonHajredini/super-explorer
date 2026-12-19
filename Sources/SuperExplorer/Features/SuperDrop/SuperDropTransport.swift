import Foundation
import Network
import SuperExplorerCore

/// How the hello reaches other computers and theirs reach us. Two implementations: Bonjour (the real one, rule book §1) and, under
/// `SE_E2E=1` with `SE_SUPERDROP_NETWORK_DIR`, a shared folder — so a test never raises the Local Network question. Both hand the
/// SAME TXT bytes to the same Core decoder (`SuperDropHello.decode`).
@MainActor
protocol SuperDropTransport: AnyObject {
    /// "bonjour" | "directory" | "none" — what `features.superdrop.transport` says.
    var name: String { get }
    /// Announce `hello` and keep telling `onResults` the TXT records of every Super Drop service that is there now (the whole set, each time).
    func start(
        hello: SuperDropHello, onResults: @escaping @MainActor ([Data]) -> Void, onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void)
    func stop()
}

struct SuperDropTransportStatus: Equatable {
    var advertising = false
    var browsing = false
    /// A sentence for the log / test state when something is wrong (the Local Network answer was no, the port could not open).
    var problem: String?
}

// MARK: Bonjour

/// `_sxnearby._tcp` on `local.`: an `NWListener` that advertises the service with the TXT record, and an `NWBrowser` that finds the others.
/// `includePeerToPeer` stays off: no AWDL, only the network the computer is on (rule book §1.5).
@MainActor
final class SuperDropBonjourTransport: SuperDropTransport {
    let name = "bonjour"
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var status = SuperDropTransportStatus()
    private var onStatus: (@MainActor (SuperDropTransportStatus) -> Void)?
    private var onResults: (@MainActor ([Data]) -> Void)?

    func start(
        hello: SuperDropHello, onResults: @escaping @MainActor ([Data]) -> Void, onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void
    ) {
        self.onResults = onResults
        self.onStatus = onStatus
        startListener(hello)
        startBrowser()
    }

    func stop() {
        listener?.cancel()
        browser?.cancel()
        listener = nil
        browser = nil
        status = SuperDropTransportStatus()
        onStatus?(status)
    }

    private func change(_ edit: (inout SuperDropTransportStatus) -> Void) {
        edit(&status)
        onStatus?(status)
    }

    private func startListener(_ hello: SuperDropHello) {
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(
                name: hello.id.instanceName, type: SuperDropHello.serviceType, domain: SuperDropHello.domain,
                txtRecord: NWTXTRecord(hello.txtData()))
            // NB1 only announces: whoever connects is let go at once (NB2 answers with TLS here)
            listener.newConnectionHandler = { $0.cancel() }
            listener.stateUpdateHandler = { [weak self] state in
                let advertising: Bool?
                var problem: String?
                switch state {
                case .ready: advertising = true
                case .failed(let error): advertising = false; problem = "The listener failed: \(error)"
                case .waiting(let error): advertising = false; problem = "The listener is waiting: \(error)"
                case .cancelled: advertising = false
                default: advertising = nil
                }
                guard let advertising else { return }
                Task { @MainActor [weak self] in self?.change { $0.advertising = advertising; $0.problem = problem ?? $0.problem } }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            change { $0.problem = "The listener could not start: \(error)" }
        }
    }

    private func startBrowser() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: SuperDropHello.serviceType, domain: SuperDropHello.domain), using: parameters)
        browser.stateUpdateHandler = { [weak self] state in
            let browsing: Bool?
            var problem: String?
            switch state {
            case .ready: browsing = true
            case .failed(let error): browsing = false; problem = "The browser failed: \(error)"
            case .waiting(let error): browsing = false; problem = "The browser is waiting: \(error)"
            case .cancelled: browsing = false
            default: browsing = nil
            }
            guard let browsing else { return }
            Task { @MainActor [weak self] in self?.change { $0.browsing = browsing; $0.problem = problem ?? $0.problem } }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            var records: [Data] = []
            for result in results {
                if case .bonjour(let txt) = result.metadata { records.append(txt.data) }
            }
            Task { @MainActor [weak self] in self?.onResults?(records) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }
}

// MARK: shared folder (e2e)

/// `<folder>/<id>.json` = `{"txt": <base64 of the TXT wire form>, "port": n, "pid": n}`. Every app writes its own file and removes it
/// when it quits; it reads the others' by watching the folder (FSEvents) plus a one-second look that also drops files whose process is
/// gone (a killed app leaves its file behind). Only under `SE_E2E=1`.
@MainActor
final class SuperDropDirectoryTransport: SuperDropTransport {
    let name = "directory"
    private let folder: URL
    private var file: URL?
    private var token: DirectoryWatcher.Token?
    private var timer: Timer?
    private var onResults: (@MainActor ([Data]) -> Void)?
    private var last: [Data] = []

    init(folder: URL) { self.folder = folder }

    private struct Record: Codable {
        var txt: Data
        var port: Int
        var pid: Int32
    }

    func start(
        hello: SuperDropHello, onResults: @escaping @MainActor ([Data]) -> Void, onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void
    ) {
        self.onResults = onResults
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(hello.id.compact + ".json")
        self.file = file
        let record = Record(txt: hello.txtData(), port: 0, pid: ProcessInfo.processInfo.processIdentifier)
        do {
            try JSONEncoder().encode(record).write(to: file, options: .atomic)
            onStatus(SuperDropTransportStatus(advertising: true, browsing: true, problem: nil))
        } catch {
            onStatus(SuperDropTransportStatus(advertising: false, browsing: true, problem: "The announcement could not be written: \(error)"))
        }
        token = AppServices.shared.directories.watcher.watch(folder) { [weak self] in self?.read() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.read() } }
        read()
    }

    func stop() {
        token?.cancel()
        token = nil
        timer?.invalidate()
        timer = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        last = []
    }

    private func read() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var records: [Data] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let url = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(Record.self, from: data) else { continue }
            // a killed app leaves its file: its process says whether it is still there
            if record.pid > 0, kill(record.pid, 0) != 0, errno == ESRCH { continue }
            records.append(record.txt)
        }
        guard records != last else { return }
        last = records
        onResults?(records)
    }
}

/// Under e2e with no shared folder and no `SE_E2E_REAL_BONJOUR`: nothing is announced and nothing is looked for.
@MainActor
final class SuperDropSilentTransport: SuperDropTransport {
    let name = "none"
    func start(
        hello: SuperDropHello, onResults: @escaping @MainActor ([Data]) -> Void, onStatus: @escaping @MainActor (SuperDropTransportStatus) -> Void
    ) {
        onResults([])
        onStatus(SuperDropTransportStatus())
    }
    func stop() {}
}
