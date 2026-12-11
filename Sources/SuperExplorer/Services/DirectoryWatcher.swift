import CoreServices
import Foundation

/// Watches folders with FSEvents (file-level events, 150 ms coalescing). Ref-counted per folder: every pane / window that
/// shows a folder joins ONE stream; the stream ends with its last watcher. Events of subfolders are filtered out
/// (FSEvents is recursive, a listing is not), so only changes to the folder's own entries — and to the folder itself —
/// reach a handler.
final class DirectoryWatcher {
    /// What `unwatch` needs; drop it with `cancel()`.
    final class Token {
        fileprivate let key: String
        fileprivate let id: UUID
        fileprivate weak var owner: DirectoryWatcher?
        fileprivate var active = true
        fileprivate init(key: String, id: UUID, owner: DirectoryWatcher) {
            self.key = key
            self.id = id
            self.owner = owner
        }
        func cancel() {
            guard active else { return }
            active = false
            owner?.remove(key: key, id: id)
        }
    }

    private final class Watch {
        let stream: FSEventStreamRef
        let box: Unmanaged<Box>
        var handlers: [UUID: @MainActor () -> Void] = [:]
        /// `FSEventStreamStart` was called (a stream that never started must not be stopped).
        var started = false
        init(stream: FSEventStreamRef, box: Unmanaged<Box>) {
            self.stream = stream
            self.box = box
        }
    }

    /// The C callback's context. It runs on FSEvents' queue, so it holds only Sendable things.
    fileprivate nonisolated final class Box: Sendable {
        let folder: String
        let deliver: @Sendable (Bool) -> Void
        init(folder: String, deliver: @escaping @Sendable (Bool) -> Void) {
            self.folder = folder
            self.deliver = deliver
        }
    }

    private var watches: [String: Watch] = [:]
    /// e2e only (`SE_WATCH_START_DELAY_MS`): start every stream this late, so a test can change a folder while it is blind.
    private let startDelayMilliseconds: Int
    private let queue = DispatchQueue(label: "app.superexplorer.fsevents", qos: .utility)

    init(startDelayMilliseconds: Int = 0) { self.startDelayMilliseconds = startDelayMilliseconds }

    /// How many folders are being watched (the test driver reports it).
    var watchedFolderCount: Int { watches.count }

    /// Call `handler` (on the main actor) whenever something in `folder` changes. Cancel the token to stop.
    func watch(_ folder: URL, handler: @escaping @MainActor () -> Void) -> Token {
        let key = folder.realPath
        let id = UUID()
        if let existing = watches[key] {
            existing.handlers[id] = handler
            return Token(key: key, id: id, owner: self)
        }
        let box = Box(folder: key) { [weak self] _ in
            Task { @MainActor [weak self] in self?.fire(key: key) }
        }
        let unmanaged = Unmanaged.passRetained(box)
        var context = FSEventStreamContext(
            version: 0, info: unmanaged.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard
            let stream = FSEventStreamCreate(
                kCFAllocatorDefault, fsEventsCallback, &context, [key] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15, flags)
        else {
            unmanaged.release()
            return Token(key: key, id: id, owner: self)  // cannot watch: the token is inert
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        let watch = Watch(stream: stream, box: unmanaged)
        watch.handlers[id] = handler
        watches[key] = watch
        if startDelayMilliseconds > 0 {
            let delay = startDelayMilliseconds
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delay))
                // the watch may have ended (and its stream been released) while it waited
                if let self, let current = self.watches[key], current === watch { watch.started = FSEventStreamStart(stream) }
            }
        } else {
            watch.started = FSEventStreamStart(stream)
        }
        return Token(key: key, id: id, owner: self)
    }

    private func fire(key: String) {
        guard let watch = watches[key] else { return }
        for handler in watch.handlers.values { handler() }
    }

    fileprivate func remove(key: String, id: UUID) {
        guard let watch = watches[key] else { return }
        watch.handlers[id] = nil
        guard watch.handlers.isEmpty else { return }
        watches[key] = nil
        if watch.started { FSEventStreamStop(watch.stream) }
        FSEventStreamInvalidate(watch.stream)
        FSEventStreamRelease(watch.stream)
        // The callback runs on `queue` and may be in the middle of a batch right now: it reads the box. The queue is serial,
        // so releasing the box ON it happens strictly after any callback that is still running (releasing it here, on the
        // main thread, was a use-after-free waiting for a busy folder).
        let box = watch.box
        queue.async { box.release() }
    }
}

/// FSEvents callback (its own queue). Decides whether any event concerns the watched folder's own entries.
private nonisolated func fsEventsCallback(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let box = Unmanaged<DirectoryWatcher.Box>.fromOpaque(info).takeUnretainedValue()
    let list = unsafeBitCast(paths, to: CFArray.self) as? [String] ?? []
    let folder = box.folder
    var relevant = false
    for (i, path) in list.enumerated() {
        let flag = i < count ? flags[i] : 0
        let mustScan = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0
        let rootChanged = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
        if mustScan || rootChanged || path == folder || parent(of: path) == folder {
            relevant = true
            break
        }
    }
    if relevant { box.deliver(true) }
}

private nonisolated func parent(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    let parent = String(path[..<slash])
    return parent.isEmpty ? "/" : parent
}
