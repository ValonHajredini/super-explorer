import Foundation

/// Lets at most `limit` jobs run at once, and hands a freed slot to the job that asked LAST. For thumbnails this is the
/// right order: the tiles on screen now asked after the ones that have already scrolled past, so they are served first, and a
/// job whose task is cancelled while it waits (its tile scrolled away) simply leaves the queue.
public actor LIFOGate {
    public let limit: Int
    private var running = 0
    private var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []
    private var nextID: UInt64 = 0
    private var peak = 0

    public init(limit: Int) { self.limit = max(1, limit) }

    public var runningCount: Int { running }
    public var waitingCount: Int { waiters.count }
    /// The most jobs that ever ran at the same time (a test checks it never passed `limit`).
    public var peakRunning: Int { peak }

    /// Wait for a slot. Throws `CancellationError` when the calling task is cancelled before it got one. A caller that got
    /// the slot must `release()` it.
    public func acquire() async throws {
        try Task.checkCancellation()
        if running < limit {
            running += 1
            peak = max(peak, running)
            return
        }
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // this body runs on the actor, so the cancellation handler (which hops onto the actor) always finds the waiter
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Give the slot back; the newest waiter, if any, takes it over.
    public func release() {
        if let next = waiters.popLast() {
            next.continuation.resume()  // the slot moves to the waiter: `running` stays
        } else {
            running = max(0, running - 1)
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}
