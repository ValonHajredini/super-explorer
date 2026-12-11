import Foundation
import Synchronization

/// Which transfers may run side by side, and which must take turns.
///
/// Transfers that have nothing to do with each other — other folders, other disks — run at the same time. Two that touch the same tree
/// must not: one would read what the other is still writing (a copy of a half-copied folder, reported as done), move a folder away
/// from under the one writing into it, or — "A into B" while "B into A" — each would copy the other's growing copy for ever. So a
/// transfer waits for every earlier one whose paths overlap its own: a path of the one is the same as, inside, or around a path of the
/// other. The paths are what a transfer reads (its sources) and where it writes (its destination folder).
///
/// "Overlap" errs on the side of waiting: paths are compared resolved (`realpath`), in one Unicode form and ignoring case. Waiting when
/// it was not needed costs time; not waiting costs files. (Hap's `lanes.ts`, E2.10.)
///
/// Use: `let arrival = lanes.arrive(sources:destination:)` at the moment the user acts (synchronous: it fixes the order), then
/// `await arrival.ticket()`, `await lanes.ready(ticket, cancel:)` before the work, and `lanes.release(ticket)` when it — the journal
/// entry included — is over.
public final class TransferLanes: Sendable {
    /// A place in the order.
    public struct Ticket: Sendable, Equatable {
        public let id: Int
        /// An earlier transfer overlaps: this one has to wait for it.
        public let isWaiting: Bool
    }

    /// A place being worked out (`arrive`): the paths are resolved off the caller's thread, in the order the transfers came.
    public struct Arrival: Sendable {
        fileprivate let slot: Slot
        public func ticket() async -> Ticket { await slot.value() }
    }

    fileprivate final class Slot: Sendable {
        private struct State {
            var ticket: Ticket?
            var waiters: [CheckedContinuation<Ticket, Never>] = []
        }
        private let state = Mutex(State())

        func fulfil(_ ticket: Ticket) {
            let waiters: [CheckedContinuation<Ticket, Never>] = state.withLock {
                $0.ticket = ticket
                defer { $0.waiters = [] }
                return $0.waiters
            }
            for waiter in waiters { waiter.resume(returning: ticket) }
        }

        func value() async -> Ticket {
            await withCheckedContinuation { continuation in
                let ready: Ticket? = state.withLock {
                    if let ticket = $0.ticket { return ticket }
                    $0.waiters.append(continuation)
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }
    }

    private struct Lane {
        var keys: [String]
        /// The lanes this one still waits for.
        var ahead: Set<Int>
        var waiter: CheckedContinuation<Void, Never>?
        /// Stop waiting (the transfer was cancelled); the lane keeps its place until `release`.
        var stopWaiting = false
    }

    private struct State {
        var lanes: [Int: Lane] = [:]
        var order: [Int] = []
        var nextID = 0
    }

    private let state = Mutex(State())
    /// One at a time, in order: working out the keys of one transfer never lets a later one overtake it.
    private let arrivals = DispatchQueue(label: "app.superexplorer.transfers.arrivals")

    public init() {}

    // MARK: arriving

    /// A transfer of `sources` into `destination` takes its place in the order of the calls. Returns at once.
    public func arrive(sources: [URL], destination: URL) -> Arrival {
        let slot = Slot()
        arrivals.async { [self] in
            slot.fulfil(enter(keys: Self.keys(sources: sources, destination: destination)))
        }
        return Arrival(slot: slot)
    }

    /// A place behind every running or waiting transfer that overlaps `keys`. Synchronous, so the order is the order of the calls.
    public func enter(keys: [String]) -> Ticket {
        state.withLock { state in
            state.nextID += 1
            let id = state.nextID
            let ahead = Set(state.order.filter { other in state.lanes[other].map { Self.overlap($0.keys, keys) } ?? false })
            state.lanes[id] = Lane(keys: keys, ahead: ahead)
            state.order.append(id)
            return Ticket(id: id, isWaiting: !ahead.isEmpty)
        }
    }

    // MARK: waiting and leaving

    /// Returns when no earlier transfer overlaps any more — at once for one that has nothing to do with the others — or as soon as
    /// `cancel` fires (the transfer then runs its (empty) work and leaves).
    public func ready(_ ticket: Ticket, cancel: TransferTracker? = nil) async {
        let token = cancel?.onCancel { [self] in stopWaiting(ticket) }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let proceed: Bool = state.withLock { state in
                guard var lane = state.lanes[ticket.id] else { return true }
                if lane.ahead.isEmpty || lane.stopWaiting { return true }
                lane.waiter = continuation
                state.lanes[ticket.id] = lane
                return false
            }
            if proceed { continuation.resume() }
        }
        if let token { cancel?.removeCancelHandler(token) }
    }

    private func stopWaiting(_ ticket: Ticket) {
        let waiter: CheckedContinuation<Void, Never>? = state.withLock { state in
            guard var lane = state.lanes[ticket.id] else { return nil }
            lane.stopWaiting = true
            let waiter = lane.waiter
            lane.waiter = nil
            state.lanes[ticket.id] = lane
            return waiter
        }
        waiter?.resume()
    }

    /// The transfer is over (always call it): the ones waiting for it may go.
    public func release(_ ticket: Ticket) {
        let ready: [CheckedContinuation<Void, Never>] = state.withLock { state in
            guard state.lanes.removeValue(forKey: ticket.id) != nil else { return [] }
            state.order.removeAll { $0 == ticket.id }
            var resumable: [CheckedContinuation<Void, Never>] = []
            for id in state.order {
                guard var lane = state.lanes[id], lane.ahead.remove(ticket.id) != nil else { continue }
                if lane.ahead.isEmpty, let waiter = lane.waiter {
                    resumable.append(waiter)
                    lane.waiter = nil
                }
                state.lanes[id] = lane
            }
            return resumable
        }
        for waiter in ready { waiter.resume() }
    }

    /// How many transfers hold a place (running or waiting).
    public var count: Int { state.withLock { $0.lanes.count } }

    // MARK: the paths of a transfer

    /// Past this many sources in one folder the folder itself stands for them (keeps the comparison cheap).
    static let sourcesPerFolder = 32
    /// A disk that does not answer (a dead network share) must not hold up the order for long.
    static let resolveTimeout: TimeInterval = 1

    /// The paths a transfer touches, comparable with `overlap`: its destination folder, and each source as its (resolved) folder plus its
    /// own name (the item itself may be a link, which is never followed).
    public static func keys(sources: [URL], destination: URL) -> [String] {
        var keys: Set<String> = [fold(resolved(destination.path))]
        var byFolder: [String: Set<String>] = [:]
        for source in sources {
            let path = PathUtil.normalize(source.path)
            let folder = (path as NSString).deletingLastPathComponent
            byFolder[folder.isEmpty ? "/" : folder, default: []].insert((path as NSString).lastPathComponent)
        }
        for (folder, names) in byFolder {
            let real = resolved(folder)
            if names.count > sourcesPerFolder {
                keys.insert(fold(real))
            } else {
                for name in names { keys.insert(fold(real == "/" ? "/\(name)" : "\(real)/\(name)")) }
            }
        }
        return keys.sorted()
    }

    static func fold(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    private final class ResolveBox: Sendable {
        let value = Mutex<String?>(nil)
    }

    /// `path` resolved, or as written when it cannot be (or not soon enough). Never throws, never waits long.
    static func resolved(_ path: String) -> String {
        let written = PathUtil.normalize(path)
        let box = ResolveBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let real = URL(fileURLWithPath: written).realPath
            box.value.withLock { $0 = real }
            done.signal()
        }
        if done.wait(timeout: .now() + resolveTimeout) == .success { return box.value.withLock { $0 } ?? written }
        return written
    }

    /// Is `inner` the same path as `outer` or inside it?
    static func within(_ inner: String, _ outer: String) -> Bool {
        inner == outer || inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/")
    }

    /// Does a path of the one lie on, in or around a path of the other?
    public static func overlap(_ a: [String], _ b: [String]) -> Bool {
        a.contains { x in b.contains { y in within(x, y) || within(y, x) } }
    }
}
