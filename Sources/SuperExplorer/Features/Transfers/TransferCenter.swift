import AppKit
import Observation
import SuperExplorerCore

/// Every copy, move and duplicate of the app is a transfer, and they all run through here (Hap's E2.10, natively):
///
/// - it runs the work OFF the main thread (a GCD queue, not the Swift pool: a copy blocks its thread for as long as it takes), next to
///   a budgeted pre-walk that gives the bar its total;
/// - transfers that share no folder run side by side; the ones that touch the same folders take turns (`TransferLanes`), the waiting
///   one says so and can be cancelled;
/// - a transfer that has run ~0.4 s is *shown* (toolbar ring + popover, an `NSProgress` published to the system); a quick one never is,
///   and a move on the same disk is a rename — over before it could be;
/// - Cancel stops the copy at its next chunk and the item in progress is removed again; what finished stays and is journaled by the
///   caller as usual, originals are never touched; quitting cancels every transfer first (`TransferQuit`).
///
/// It belongs to the app, not to a window: closing the window that started a transfer does not stop it, and every window's toolbar shows
/// the same list.
@Observable
final class TransferCenter {
    static let shared = TransferCenter()

    /// Running and waiting transfers, in the order they started.
    private(set) var transfers: [Transfer] = []
    /// Questions that wait for an answer (Super Drop's incoming files): the ring shows while there is one, the popover draws them above
    /// the transfers. Set by whoever asks; never opened by themselves (see `TransferUIController`).
    var questions: [any TransferQuestionCard] = []
    /// The ones old enough to be shown.
    var visible: [Transfer] { transfers.filter(\.isVisible) }

    /// How far along everything shown that is running is, 0…1 — `nil` when any of it has no honest percentage (the ring then turns instead).
    /// A transfer waiting for its turn has done nothing and counts for nothing yet.
    var overallFraction: Double? {
        let running = visible.filter { !$0.isWaiting && !$0.isPaused }
        guard !running.isEmpty else { return nil }
        var done: Int64 = 0
        var total: Int64 = 0
        for transfer in running {
            guard let all = transfer.snapshot.bytesTotal, all > 0, transfer.fraction != nil else { return nil }
            done += min(transfer.snapshot.bytesDone, all)
            total += all
        }
        return total > 0 ? Double(done) / Double(total) : nil
    }

    /// Everything shown waits for another computer (NB6): the ring stays, filled where the transfers stopped, and does not turn.
    var allPaused: Bool { !visible.isEmpty && visible.allSatisfy(\.isPaused) }

    /// How far the paused transfers are (0…1), for the ring while all of them wait.
    var pausedFraction: Double {
        var done: Int64 = 0
        var total: Int64 = 0
        for transfer in visible {
            guard let all = transfer.snapshot.bytesTotal, all > 0 else { continue }
            done += min(transfer.snapshot.bytesDone, all)
            total += all
        }
        return total > 0 ? Double(done) / Double(total) : 0
    }

    @ObservationIgnored private let lanes = TransferLanes()
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    /// Where the blocking copy runs. A copy holds its thread until it is done, so these are not Swift-concurrency tasks.
    private static let workQueue = DispatchQueue(label: "app.superexplorer.transfers.work", qos: .userInitiated, attributes: .concurrent)

    private init() {}

    var hasTransfers: Bool { !transfers.isEmpty }

    // MARK: starting

    /// The user asked for a transfer. **Synchronous**, so transfers keep the order of the user's actions (turns are given in that order);
    /// then `await run(transfer, …)`.
    func begin(kind: TransferKind, sources: [URL], destination: URL, window: NSWindow?) -> Transfer {
        let throttle = AppServices.shared.environment.copyThrottleMilliseconds
        let transfer = Transfer(
            kind: kind, itemCount: Set(sources.map(\.fileNormalized)).count, destination: destination.fileNormalized,
            tracker: TransferTracker(throttleMilliseconds: throttle),
            arrival: lanes.arrive(sources: sources, destination: destination), window: window)
        transfers.append(transfer)
        startHeartbeat()
        return transfer
    }

    /// A transfer over the network (Super Drop, NB2): no folders to take turns over, no pre-walk, and its bytes are counted by the line itself.
    /// The caller writes the tracker (`add(bytes:)`, `setTotals`) and ends it with `endNetwork`; Cancel reaches `tracker.onCancel`.
    func beginNetwork(kind: TransferKind, title: String, total: Int64, window: NSWindow?) -> Transfer {
        let throttle = AppServices.shared.environment.copyThrottleMilliseconds
        let transfer = Transfer(
            kind: kind, itemCount: 1, destination: FileManager.default.homeDirectoryForCurrentUser,
            tracker: TransferTracker(throttleMilliseconds: throttle), arrival: nil, window: window, titleOverride: title)
        transfer.tracker.setTotals(bytes: total, files: 1)
        transfers.append(transfer)
        startHeartbeat()
        return transfer
    }

    /// The network transfer is over, whatever way.
    func endNetwork(_ transfer: Transfer) {
        transfer.finish()
        transfers.removeAll { $0 === transfer }
    }

    /// Run `work` (a blocking call of `FileOperations` that takes the tracker) as `transfer`, once it is its turn. `finished` runs on the
    /// main thread with what the work answered — record the journal and show failures there: the transfers waiting for this one start
    /// only after it, so the journal keeps their order. A transfer cancelled while it waited runs its work with a tracker that says
    /// cancelled, which returns at once.
    @discardableResult
    func run<Result: Sendable>(
        _ transfer: Transfer, sources: [URL], mode: PasteMode, measure: Bool = true,
        work: @escaping @Sendable (FileOperations, TransferTracker) -> Result, finished: (Result) -> Void
    ) async -> Result {
        let tracker = transfer.tracker
        guard let arrival = transfer.arrival else { fatalError("a network transfer is not run by run(_:)") }
        let ticket = await arrival.ticket()
        if ticket.isWaiting { tracker.setWaiting(true) }
        await lanes.ready(ticket, cancel: tracker)
        tracker.setWaiting(false)

        // the pre-walk runs next to the copy: it only gives the bar its total, and gives up when it takes long
        let destination = transfer.destination
        // (an extraction sets its own totals from the archive's table of contents: there is nothing on disk to walk)
        let walk = measure ? Task.detached(priority: .utility) {
            var info = stat()
            let device: dev_t? = stat(destination.path, &info) == 0 ? info.st_dev : nil
            let measured = TransferMeasure.measure(sources, mode: mode, destinationDevice: device, isCancelled: { Task.isCancelled || tracker.isCancelled })
            if let measured { tracker.setTotals(bytes: measured.bytes, files: measured.files) }
        } : nil

        let operations = AppServices.shared.fileOperations
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
            Self.workQueue.async { continuation.resume(returning: work(operations, tracker)) }
        }
        walk?.cancel()

        transfer.finish()
        finished(result)
        transfers.removeAll { $0 === transfer }
        lanes.release(ticket)
        return result
    }

    // MARK: the heartbeat

    /// ~8 looks a second while anything runs: counters → the rows, the ring, the published progress.
    private func startHeartbeat() {
        guard heartbeat == nil else { return }
        heartbeat = Task { [weak self] in
            while let self, !self.transfers.isEmpty {
                let now = ProcessInfo.processInfo.systemUptime
                for transfer in self.transfers { transfer.refresh(now: now) }
                try? await Task.sleep(for: .milliseconds(125))
            }
            self?.heartbeat = nil
        }
    }

    // MARK: stopping

    /// Cancel everything and wait (at most `timeout`) until every transfer is over: the item in progress removed again, nothing
    /// half-written left. What the quit does.
    func cancelAllAndWait(timeout: Duration) async {
        guard !transfers.isEmpty else { return }
        // a Super Drop transfer is put away, not cancelled: it goes on at the next launch (NB6); a copy or move is cancelled as before
        for transfer in transfers where transfer.onQuit?() != true { transfer.cancel() }
        let deadline = ContinuousClock.now + timeout
        while !transfers.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Cancel one (the row's × button; the test seam presses the same).
    func cancel(_ id: UUID) { transfers.first { $0.id == id }?.cancel() }
}
