import Foundation
import Network

/// What a computer reached by a typed address said about itself in its hello (rule book §19.4).
public struct SuperDropConnectInfo: Equatable, Sendable {
    public var id: SuperDropID
    public var name: String
    public var os: String
    /// The protocol numbers its hello listed.
    public var versions: [Int]
    public var appVersion: String?
    public init(id: SuperDropID, name: String, os: String, versions: [Int], appVersion: String?) {
        self.id = id
        self.name = name
        self.os = os
        self.versions = versions
        self.appVersion = appVersion
    }
}

/// How a typed connection ended (rule book §19.4). The words are `SuperDropConnectText`'s.
public enum SuperDropConnectResult: Equatable, Sendable {
    /// The line came up, the certificate gave this ID and the hello was read. (Whether the versions work together is `SuperDropCompatibility`'s question.)
    case found(SuperDropConnectInfo)
    /// The other computer would not take the connection (§14: hidden from this one, blocked, or tired of it): `error busy`, maybe with a wait.
    case refused(waitSeconds: Int?)
    /// Something answered, but it is not Super Drop (no certificate, another protocol, something that is not a hello).
    case notSuperDrop
    /// The TLS handshake failed.
    case tlsFailed
    /// A retry of a remembered computer: the certificate belongs to another computer than the one remembered at this address. The line was closed at the handshake: nothing was
    /// read from it, nothing was sent beyond the handshake, and the computer is not added (§19.4).
    case wrongComputer
    /// Nothing answered, or the line never came up in time.
    case noAnswer
}

/// NB12 (rule book §19.4): a line opened to an address a person typed. It is an ordinary §8 line: it connects, the certificate gives the ID (§8.3, no ID to compare with),
/// the other computer says its hello — **after** it has decided whether it may tell this one anything — and the line is closed. Nothing is sent and nothing is asked.
/// **Everything runs on `queue`.**
public final class SuperDropConnectSession: @unchecked Sendable {  // confined to `queue`
    public let queue: DispatchQueue
    private let line: SuperDropLine
    private let refusal: SuperDropRefusal
    private let timeoutSeconds: Double
    private var timer: DispatchWorkItem?
    private var ended = false
    private var learned: SuperDropID?

    /// Called once, on the session's queue.
    public var onResult: (@Sendable (SuperDropConnectResult) -> Void)?

    /// `expecting`: the ID a remembered computer had (a quiet retry); the handshake then refuses any other certificate. `nil` = the first time, the certificate gives the ID (§8.3).
    public init(endpoint: NWEndpoint, tls: SuperDropTLS, expecting: SuperDropID? = nil, timeoutSeconds: Double = Double(SuperDropReceiving.helloSeconds)) {
        queue = DispatchQueue(label: "app.superexplorer.superdrop.connect")
        let refusal = SuperDropRefusal()
        self.refusal = refusal
        let connection = NWConnection(to: endpoint, using: tls.parameters(expecting: expecting, onRefused: { refusal.set($0) }))
        line = SuperDropLine(connection: connection, queue: queue)
        self.timeoutSeconds = timeoutSeconds
    }

    public func start() {
        queue.async { [self] in
            line.onReady = { [self] peer in
                // no certificate: no conversation (§8.3)
                guard let peer else { return finish(.notSuperDrop) }
                learned = peer
            }
            line.onFrame = { [self] frame in received(frame) }
            line.onBadFrame = { [self] in finish(.notSuperDrop) }
            line.onEnd = { [self] ending in
                switch ending {
                case .failed(let text): finish(Self.classify(text, refusal: refusal.text))
                case .peerClosed: finish(learned == nil ? .noAnswer : .notSuperDrop)
                case .cancelled: finish(.noAnswer)
                }
            }
            let item = DispatchWorkItem { [weak self] in self?.finish(.noAnswer) }
            timer = item
            queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: item)
            line.start()
        }
    }

    public func cancel() { queue.async { [self] in finish(.noAnswer) } }

    private func received(_ frame: SuperDropFrame) {
        guard !ended else { return }
        guard case .control(let json) = frame, case .success(let message) = SuperDropMessages.decode(json) else { return finish(.notSuperDrop) }
        switch message {
        case .ping: return
        case .error(let code, _, _):
            finish(code == "busy" ? .refused(waitSeconds: SuperDropMessages.errorWait(json)) : .notSuperDrop)
        case .hello(let versions, let name, let os):
            guard let id = learned else { return finish(.notSuperDrop) }
            finish(.found(SuperDropConnectInfo(id: id, name: SuperDropName.clean(name), os: os, versions: versions, appVersion: SuperDropMessages.helloAppVersion(json))))
        default:
            finish(.notSuperDrop)
        }
    }

    /// The system's error text, read the way the line gives it (`"\(NWError)"`): a refusal or a missing route is "nothing answered"; the handshake the other end broke is a TLS failure.
    static func classify(_ text: String, refusal: String?) -> SuperDropConnectResult {
        if let refusal {
            if refusal.hasPrefix("wrong computer") { return .wrongComputer }
            if refusal.hasPrefix("wrong protocol") || refusal.hasPrefix("no certificate") { return .notSuperDrop }
            return .tlsFailed
        }
        let lower = text.lowercased()
        if lower.contains("tls") || lower.contains("ssl") || lower.contains("-98") { return .tlsFailed }
        return .noAnswer
    }

    private func finish(_ result: SuperDropConnectResult) {
        guard !ended else { return }
        ended = true
        timer?.cancel()
        line.finish()
        let callback = onResult
        onResult = nil
        callback?(result)
    }
}
