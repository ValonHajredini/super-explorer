import Foundation
import Synchronization

/// What a transfer's first receiving session offers an extra line (NB8, rule book §15.2). Called on the extra line's own queue.
public protocol SuperDropLaneHost: AnyObject, Sendable {
    /// An extra line passed the join check as lane `lane` (1…3). The host sets the line's callbacks (it is on the line's queue) and takes its frames from now on.
    func attachLane(_ lane: Int, line: SuperDropLine)
}

/// Who may join which transfer (§15.2): a transfer is registered when its receiver says `accept`, with the ID of the computer it was agreed with and a token only the two computers know (it
/// travels inside the TLS line). A join is checked here and nowhere else, so the rules are one function with one test.
public final class SuperDropLaneRegistry: Sendable {
    public static let maxLines = 4

    public enum Join: Sendable {
        case joined(host: SuperDropLaneHost, lane: Int)
        /// Wrong transfer, wrong computer, wrong token, no lane free, a finished transfer: all the same answer on the wire (`error unknown`) and nothing is written.
        case refused
    }

    private struct Entry {
        var token: String
        var peer: SuperDropID
        weak var host: SuperDropLaneHost?
        var used: Set<Int> = [0]
        /// How many lines in all the receiving computer takes for this transfer (1…4).
        var cap = SuperDropLaneRegistry.maxLines
    }

    private let state = Mutex<[String: Entry]>([:])

    public init() {}

    /// A transfer was accepted and wants extra lines.
    public func register(id: String, token: String, peer: SuperDropID, host: SuperDropLaneHost, cap: Int = SuperDropLaneRegistry.maxLines) {
        state.withLock { $0[id] = Entry(token: token, peer: peer, host: host, cap: max(1, min(cap, Self.maxLines))) }
    }

    /// The transfer is over (finished, cancelled, paused): no line joins it any more.
    /// `host`: only the session that registered it may take it away (a newer line may have taken the transfer over, §13.7).
    public func unregister(id: String, host: SuperDropLaneHost) {
        state.withLock { if $0[id]?.host === host { $0[id] = nil } }
    }

    /// A line that showed `peer`'s key and says `join {id, tok}`.
    public func join(id: String, token: String, peer: SuperDropID) -> Join {
        state.withLock {
            guard var entry = $0[id], entry.peer == peer, Self.sameToken(entry.token, token), let host = entry.host, entry.cap > 1,
                let lane = (1..<entry.cap).first(where: { !entry.used.contains($0) })
            else { return .refused }
            entry.used.insert(lane)
            $0[id] = entry
            return .joined(host: host, lane: lane)
        }
    }

    /// The token a line shows against the one that was handed out: every byte is looked at whatever the first difference is, so the time it takes says nothing about how much of a guess was right (§15.3).
    static func sameToken(_ expected: String, _ shown: String) -> Bool {
        let a = Array(expected.utf8), b = Array(shown.utf8)
        var difference = a.count ^ b.count
        for index in 0..<a.count { difference |= Int(a[index] ^ (index < b.count ? b[index] : 0)) }
        return difference == 0
    }

    /// An extra line ended: its lane may be used again.
    public func leave(id: String, lane: Int, host: SuperDropLaneHost) {
        state.withLock {
            guard var entry = $0[id], entry.host === host else { return }
            entry.used.remove(lane)
            $0[id] = entry
        }
    }

    /// Lines in use for a transfer, the first included (tests, test state).
    public func count(id: String) -> Int { state.withLock { $0[id]?.used.count ?? 0 } }
}
