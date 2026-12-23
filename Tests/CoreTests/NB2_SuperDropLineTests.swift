import CryptoKit
import Foundation
import Network
import Synchronization
import Testing

@testable import SuperExplorerCore

/// A list several threads add to.
final class SyncList<T: Sendable>: Sendable {
    private let items = Mutex<[T]>([])
    func add(_ item: T) { items.withLock { $0.append(item) } }
    var all: [T] { items.withLock { $0 } }
    var isEmpty: Bool { all.isEmpty }
    var count: Int { all.count }
}

final class Box<T: Sendable>: Sendable {
    private let value: Mutex<T>
    init(_ initial: T) { value = Mutex(initial) }
    func set(_ new: T) { value.withLock { $0 = new } }
    var get: T { value.withLock { $0 } }
}

/// A receiving computer on loopback: a TLS listener on a free port that hands every line to an echo.
final class LoopbackReceiver: @unchecked Sendable {
    let listener: NWListener
    let tls: SuperDropTLS
    let queue = DispatchQueue(label: "test.receiver")
    /// The ID each accepted line's certificate showed.
    let peers = SyncList<SuperDropID?>()
    let refusals = SyncList<String>()
    private let lines = SyncList<SuperDropLine>()

    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(key: P256.Signing.PrivateKey) async throws {
        tls = try SuperDropTLS(key: key)
        let refusals = self.refusals
        listener = try NWListener(using: tls.parameters(expecting: nil, onRefused: { text in refusals.add(text) }), on: .any)
        let queue = self.queue
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let line = SuperDropLine(connection: connection, queue: queue)
            line.onReady = { [weak line] peer in
                self.peers.add(peer)
                _ = line
            }
            // echo: every control frame comes back
            line.onFrame = { [weak line] frame in line?.send(frame) }
            lines.add(line)
            line.start()
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Mutex(false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume() }
                case .failed(let error): if once.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        for line in lines.all { line.queue.async { line.close() } }
    }
}

/// What a client saw: the peer's ID, the frames it got, how the line ended.
final class LoopbackClient: @unchecked Sendable {
    let line: SuperDropLine
    let ready = Box<SuperDropID??>(nil)
    let frames = SyncList<SuperDropFrame>()
    let ending = Box<SuperDropLine.Ending?>(nil)
    let refusal = SuperDropRefusal()

    init(to port: UInt16, key: P256.Signing.PrivateKey, expecting: SuperDropID?, parameters make: ((SuperDropTLS, SuperDropID?, SuperDropRefusal) -> NWParameters)? = nil) throws {
        let tls = try SuperDropTLS(key: key)
        let refusal = self.refusal
        let parameters = make?(tls, expecting, refusal) ?? tls.parameters(expecting: expecting, onRefused: { refusal.set($0) })
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        line = SuperDropLine(connection: connection, queue: DispatchQueue(label: "test.client"))
        line.onReady = { [weak self] peer in self?.ready.set(.some(peer)) }
        line.onFrame = { [weak self] frame in self?.frames.add(frame) }
        line.onEnd = { [weak self] how in self?.ending.set(how) }
        line.start()
    }

    func waitReady() async -> Bool { await until { ready.get != nil } }
    func waitEnded() async -> Bool { await until { ending.get != nil } }
    func until(_ condition: @Sendable () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}

@Suite("NB2 · the private line (TLS 1.3 on loopback)", .serialized)
struct NB2_SuperDropLineTests {
    @Test func bothSidesLearnWhoIsAtTheOtherEnd() async throws {
        let serverKey = P256.Signing.PrivateKey()
        let clientKey = P256.Signing.PrivateKey()
        let serverID = SuperDropID.make(publicKeyX963: serverKey.publicKey.x963Representation)!
        let clientID = SuperDropID.make(publicKeyX963: clientKey.publicKey.x963Representation)!
        let receiver = try await LoopbackReceiver(key: serverKey)
        defer { receiver.stop() }
        let client = try LoopbackClient(to: receiver.port, key: clientKey, expecting: serverID)
        #expect(await client.waitReady())
        #expect(client.ready.get == .some(serverID))
        // the receiver learned the sender's ID from its certificate, nothing else
        #expect(await client.until { receiver.peers.count == 1 })
        #expect(receiver.peers.all == [clientID])

        // a frame goes there and comes back, in order
        let hello = SuperDropMessages.encode(.hello(versions: [1], name: "A", os: "mac"))
        client.line.queue.async { client.line.send(.control(hello)) }
        #expect(await client.until { client.frames.count == 1 })
        #expect(client.frames.all == [.control(hello)])
        client.line.queue.async { client.line.close() }
    }

    @Test func aClientThatExpectsAnotherComputerClosesTheLine() async throws {
        let receiver = try await LoopbackReceiver(key: P256.Signing.PrivateKey())
        defer { receiver.stop() }
        let other = SuperDropID.make(publicKeyX963: P256.Signing.PrivateKey().publicKey.x963Representation)!
        let client = try LoopbackClient(to: receiver.port, key: P256.Signing.PrivateKey(), expecting: other)
        #expect(await client.waitEnded())
        guard case .failed = client.ending.get else {
            Issue.record("the line should have failed, not \(String(describing: client.ending.get))")
            return
        }
        #expect(client.refusal.isWrongComputer)
        #expect(client.ready.get == nil)
    }

    @Test func aReceiverRefusesAClientWithNoCertificate() async throws {
        let receiver = try await LoopbackReceiver(key: P256.Signing.PrivateKey())
        defer { receiver.stop() }
        // a client that speaks TLS 1.3 with the right ALPN and shows no certificate
        let client = try LoopbackClient(to: receiver.port, key: P256.Signing.PrivateKey(), expecting: nil) { _, _, _ in
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, SuperDropTLS.alpn)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, DispatchQueue(label: "x"))
            return NWParameters(tls: tls)
        }
        #expect(await client.until { !receiver.refusals.isEmpty || client.ending.get != nil })
        #expect(receiver.peers.isEmpty)
        // no frame ever reaches the receiver's echo
        try await Task.sleep(for: .milliseconds(200))
        #expect(client.frames.isEmpty)
    }

    @Test func aReceiverRefusesAnOlderTLSOrAnotherProtocol() async throws {
        let receiver = try await LoopbackReceiver(key: P256.Signing.PrivateKey())
        defer { receiver.stop() }
        for (version, alpn) in [(tls_protocol_version_t.TLSv12, SuperDropTLS.alpn), (.TLSv13, "other/1")] {
            let client = try LoopbackClient(to: receiver.port, key: P256.Signing.PrivateKey(), expecting: nil) { tls, _, _ in
                let options = NWProtocolTLS.Options()
                let o = options.securityProtocolOptions
                sec_protocol_options_set_max_tls_protocol_version(o, version)
                sec_protocol_options_add_tls_application_protocol(o, alpn)
                sec_protocol_options_set_verify_block(o, { _, _, done in done(true) }, DispatchQueue(label: "x"))
                sec_protocol_options_set_local_identity(o, tls.testIdentity)
                return NWParameters(tls: options)
            }
            #expect(await client.waitEnded(), "\(version) / \(alpn)")
            #expect(client.ready.get == nil)
        }
        #expect(receiver.peers.isEmpty)
    }
}
