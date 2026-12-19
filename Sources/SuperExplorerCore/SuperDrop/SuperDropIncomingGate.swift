import Foundation
import Synchronization

/// How many incoming lines are open and who has a question open: counted on the listener's threads, so a lock, not the main actor.
/// Shared by the app and NB3b's login helper (the same rule book §9.6 limits).
public final class IncomingGate: Sendable {
    private struct Counts {
        var live = 0
        var asking: [SuperDropID: ObjectIdentifier] = [:]
    }
    private let counts = Mutex(Counts())

    public init() {}

    public var live: Int { counts.withLock { $0.live } }

    /// A new line: `false` when four are open already (rule book §9.6).
    public func enter() -> Bool {
        counts.withLock {
            guard $0.live < SuperDropReceiving.maxIncomingConnections else { return false }
            $0.live += 1
            return true
        }
    }

    /// A question from `peer` wants to be shown: `false` when one from the same computer is open.
    public func ask(_ peer: SuperDropID, key: ObjectIdentifier) -> Bool {
        counts.withLock {
            guard $0.asking[peer] == nil else { return false }
            $0.asking[peer] = key
            return true
        }
    }

    /// The question was answered with yes: the sender may ask the next one while this transfer runs (NB4, rule book §9.6).
    public func answered(peer: SuperDropID?, key: ObjectIdentifier) {
        guard let peer else { return }
        counts.withLock { if $0.asking[peer] == key { $0.asking[peer] = nil } }
    }

    public func leave(peer: SuperDropID?, key: ObjectIdentifier) {
        counts.withLock {
            $0.live = max(0, $0.live - 1)
            if let peer, $0.asking[peer] == key { $0.asking[peer] = nil }
        }
    }
}
