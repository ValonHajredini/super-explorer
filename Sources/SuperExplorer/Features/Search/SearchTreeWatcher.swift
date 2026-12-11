import CoreServices
import Foundation

/// Watches the searched folder and everything below it (one FSEvents stream — FSEvents is recursive) while its results are on
/// screen, so a hit that another app deletes or moves away leaves the list (`SearchSession.dropVanished`). Folder-level events,
/// coalesced over half a second: a busy tree costs one cheap check of the hits per half second, never a new walk.
/// This app's own file operations need none of it: they end in the journal, which searches again (`SearchStore`).
final class SearchTreeWatcher {
    let root: URL
    private var stream: FSEventStreamRef?
    /// `FSEventStreamStart` succeeded (a stream that never started must not be stopped).
    private var started = false
    private let box: Unmanaged<Box>
    private let queue = DispatchQueue(label: "app.superexplorer.search-watch", qos: .utility)

    /// The C callback's context. It runs on the stream's queue, so it holds only Sendable things.
    fileprivate nonisolated final class Box: Sendable {
        let deliver: @Sendable () -> Void
        init(deliver: @escaping @Sendable () -> Void) { self.deliver = deliver }
    }

    /// `nil` when the folder cannot be watched (the results then simply stay as they were found).
    init?(root: URL, onChange: @escaping @MainActor () -> Void) {
        self.root = root
        let box = Box { Task { @MainActor in onChange() } }
        let unmanaged = Unmanaged.passRetained(box)
        var context = FSEventStreamContext(version: 0, info: unmanaged.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        guard
            let stream = FSEventStreamCreate(
                kCFAllocatorDefault, searchTreeCallback, &context, [root.realPath] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        else {
            unmanaged.release()
            return nil
        }
        self.box = unmanaged
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        started = FSEventStreamStart(stream)
        if !started { stop() }
    }

    /// Ends the stream (idempotent).
    func stop() {
        guard let stream else { return }
        self.stream = nil
        if started { FSEventStreamStop(stream) }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // a callback may be running on the (serial) queue right now and read the box: release it there, after that callback
        let box = box
        queue.async { box.release() }
    }

    isolated deinit { stop() }
}

/// FSEvents callback (the watcher's queue): anything changed below the root.
private nonisolated func searchTreeCallback(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info, count > 0 else { return }
    Unmanaged<SearchTreeWatcher.Box>.fromOpaque(info).takeUnretainedValue().deliver()
}
