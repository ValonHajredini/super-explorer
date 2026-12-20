import CryptoKit
import Foundation
import Network
import Synchronization
import Testing

@testable import SuperExplorerCore

/// A computer that accepts the line and then says nothing at all (a cable pulled out, a sleeping Mac), or one that keeps its own keep-alive going.
private final class QuietReceiver: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "test.quiet-receiver")
    private let lines = SyncList<SuperDropLine>()
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(key: P256.Signing.PrivateKey, pings: Bool) async throws {
        let tls = try SuperDropTLS(key: key)
        listener = try NWListener(using: tls.parameters(expecting: nil), on: .any)
        let queue = self.queue
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let line = SuperDropLine(connection: connection, queue: queue)
            line.onFrame = { _ in }
            lines.add(line)
            line.start()
            if pings { queue.async { line.startKeepAlive(pingSeconds: 0.2, deadSeconds: 0.8) } }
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

@Suite("NB6 · the keep-alive tells a silent line from a live one", .serialized)
struct NB6_SuperDropKeepAliveTests {
    /// §13.3: a computer that sends nothing for `deadSeconds` is gone, and the line ends as a broken one — never a hang.
    @Test func aLineThatGoesSilentEndsAsBroken() async throws {
        let receiver = try await QuietReceiver(key: P256.Signing.PrivateKey(), pings: false)
        defer { receiver.stop() }
        let client = try LoopbackClient(to: receiver.port, key: P256.Signing.PrivateKey(), expecting: nil)
        #expect(await client.waitReady())
        client.line.queue.async { client.line.startKeepAlive(pingSeconds: 0.2, deadSeconds: 0.8) }
        #expect(await client.waitEnded())
        guard case .failed(let why) = client.ending.get else {
            Issue.record("the silent line should have failed, not \(String(describing: client.ending.get))")
            return
        }
        #expect(why.contains("no frame"))
        #expect(client.line.queue.sync { client.line.silentEndings } == 1)
    }

    /// The other side pings: a line with nothing to say but alive stays up well past the dead time.
    @Test func aQuietButAliveLineStaysUp() async throws {
        let receiver = try await QuietReceiver(key: P256.Signing.PrivateKey(), pings: true)
        defer { receiver.stop() }
        let client = try LoopbackClient(to: receiver.port, key: P256.Signing.PrivateKey(), expecting: nil)
        #expect(await client.waitReady())
        client.line.queue.async { client.line.startKeepAlive(pingSeconds: 0.2, deadSeconds: 0.8) }
        try await Task.sleep(for: .milliseconds(2500))  // three times the dead time
        #expect(client.ending.get == nil)
        #expect(client.line.queue.sync { client.line.silentEndings } == 0)
        client.line.queue.async { client.line.close() }
    }
}

extension NB6_SuperDropKeepAliveTests {
    /// Hashing what a big partial file already holds blocks the line's queue for longer than the dead time: `busy()` between the pieces keeps the line from being
    /// taken for dead the moment the queue is free again.
    @Test func aLongJobOnTheQueueDoesNotMakeTheLineLookDead() async throws {
        let receiver = try await QuietReceiver(key: P256.Signing.PrivateKey(), pings: false)
        defer { receiver.stop() }
        let client = try LoopbackClient(to: receiver.port, key: P256.Signing.PrivateKey(), expecting: nil)
        #expect(await client.waitReady())
        client.line.queue.async { client.line.startKeepAlive(pingSeconds: 0.2, deadSeconds: 0.5) }
        try await Task.sleep(for: .milliseconds(100))
        client.line.queue.sync {  // a job of 1.2 s, in pieces
            let end = DispatchTime.now() + 1.2
            while DispatchTime.now() < end {
                Thread.sleep(forTimeInterval: 0.05)
                client.line.busy()
            }
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(client.ending.get == nil)
        client.line.queue.async { client.line.close() }
    }
}
