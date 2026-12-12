import Foundation
import Synchronization

/// The user stopped a transfer. Thrown out of the copy engine and the file operations, caught by `FileOperations.paste` /
/// `duplicate` (which report `cancelled`) — never shown as an error.
public struct TransferCancelled: Error, Sendable, Equatable {
    public init() {}
}

/// What a running transfer has done so far, and how it is stopped. The thread that copies writes it (a byte count per chunk, a name per
/// file), the UI reads `snapshot()` a few times a second, and `cancel()` may come from anywhere. Counting is a lock and an
/// addition, so the copy loop can call it for every chunk of every file.
///
/// A transfer is the whole of one paste / duplicate: every item, `CopyEngine` underneath. `nil` instead of a tracker means "nobody
/// is watching" (the plain functions of `FileOperations`).
public final class TransferTracker: Sendable {
    /// A copy of the counters at one moment.
    public struct Snapshot: Sendable, Equatable {
        public var bytesDone: Int64 = 0
        /// Bytes the transfer will write; `nil` while unknown (the pre-walk is still running, or gave up).
        public var bytesTotal: Int64?
        public var filesDone = 0
        /// Files and links the transfer will write; `nil` while unknown.
        public var filesTotal: Int?
        /// The file being written right now ("" before the first one and after the last).
        public var currentName = ""
        /// An earlier transfer is busy in the same folders; this one has not started (`TransferLanes`).
        public var isWaiting = false

        public init(
            bytesDone: Int64 = 0, bytesTotal: Int64? = nil, filesDone: Int = 0, filesTotal: Int? = nil, currentName: String = "",
            isWaiting: Bool = false
        ) {
            self.bytesDone = bytesDone
            self.bytesTotal = bytesTotal
            self.filesDone = filesDone
            self.filesTotal = filesTotal
            self.currentName = currentName
            self.isWaiting = isWaiting
        }
    }

    private struct State {
        var snapshot = Snapshot()
        var handlers: [Int: @Sendable () -> Void] = [:]
        var nextHandler = 0
    }

    /// A pause after every chunk a copy writes (`SE_COPY_THROTTLE_MS`, e2e only; 0 = none). It also keeps the copy from cloning, so a
    /// test can watch and cancel a few megabytes.
    public let throttleMilliseconds: Int

    private let state = Mutex(State())
    private let cancelledFlag = Atomic<Bool>(false)
    /// See `init(throttleMilliseconds:onProgress:)`.
    private let progressHook: (@Sendable (TransferTracker) -> Void)?

    public init(throttleMilliseconds: Int = 0) {
        self.throttleMilliseconds = max(0, throttleMilliseconds)
        self.progressHook = nil
    }

    /// A tracker that tells `onProgress` about every step of the copy — **the tests' seam** (internal: the app never passes one).
    /// It is called **on the thread that copies**, synchronously, right after that thread counted bytes, finished a file or named the
    /// next one, and outside the lock: the copy does not go on until it returns. So a test that wants to stop a transfer "after the
    /// first item" or "inside the big file" calls `cancel()` from it, at exactly that point — never from a second thread that polls
    /// `snapshot()` and hopes to be scheduled before the copy is over (it was not, on a busy machine).
    init(throttleMilliseconds: Int, onProgress: @escaping @Sendable (TransferTracker) -> Void) {
        self.throttleMilliseconds = max(0, throttleMilliseconds)
        self.progressHook = onProgress
    }

    // MARK: reading

    public func snapshot() -> Snapshot { state.withLock { $0.snapshot } }

    // MARK: writing (the copy)

    /// Bytes just written (a negative number takes back what was counted).
    public func add(bytes: Int64) {
        guard bytes != 0 else { return }
        state.withLock { $0.snapshot.bytesDone = max(0, $0.snapshot.bytesDone + bytes) }
        progressHook?(self)
    }

    /// A file or link is complete.
    public func fileFinished() {
        state.withLock { $0.snapshot.filesDone += 1 }
        progressHook?(self)
    }

    public func setCurrent(_ name: String) {
        state.withLock { $0.snapshot.currentName = name }
        progressHook?(self)
    }

    /// What the pre-walk found (`nil`s = it gave up: the bar is indeterminate).
    public func setTotals(bytes: Int64?, files: Int?) {
        state.withLock {
            $0.snapshot.bytesTotal = bytes
            $0.snapshot.filesTotal = files
        }
    }

    public func setWaiting(_ waiting: Bool) { state.withLock { $0.snapshot.isWaiting = waiting } }

    // MARK: stopping

    public var isCancelled: Bool { cancelledFlag.load(ordering: .relaxed) }

    public func throwIfCancelled() throws {
        if isCancelled { throw TransferCancelled() }
    }

    /// Stop the transfer: the copy notices at its next chunk (or next item), a transfer that still waits for its turn stops waiting.
    /// Safe to call more than once and from any thread.
    public func cancel() {
        let handlers: [@Sendable () -> Void] = state.withLock { state in
            guard !cancelledFlag.exchange(true, ordering: .sequentiallyConsistent) else { return [] }
            let all = Array(state.handlers.values)
            state.handlers = [:]
            return all
        }
        for handler in handlers { handler() }
    }

    /// Run `handler` once when the transfer is cancelled — at once if it already was. The returned token takes it back.
    @discardableResult
    public func onCancel(_ handler: @escaping @Sendable () -> Void) -> Int {
        let token: Int? = state.withLock { state in
            if isCancelled { return nil }
            state.nextHandler += 1
            state.handlers[state.nextHandler] = handler
            return state.nextHandler
        }
        guard let token else {
            handler()
            return -1
        }
        return token
    }

    public func removeCancelHandler(_ token: Int) { state.withLock { _ = $0.handlers.removeValue(forKey: token) } }
}
