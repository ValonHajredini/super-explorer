import CoreServices
import Foundation
import SuperExplorerCore
import Synchronization

/// Tells the store which measured folders had something happen inside them: one FSEvents stream per folder it is asked to watch (a pane's
/// folder — FSEvents is recursive, so every folder that is measured on that pane's behalf is below it). Events are coalesced over half a
/// second, reduced to the set of folders where something changed (a file written, created, removed or renamed: its folder), mapped back to
/// the spelling the app uses for the root (`/tmp/x` — FSEvents says `/private/tmp/x`), and then to the measured folders they lie in
/// (`MeasuredFolders`), all on the watcher's queue: a build that writes ten thousand files is one short message to the main thread.
///
/// A brand-new stream is blind for a moment ("a stream that never started"): `liveRoots` lists the streams that have been running long
/// enough to be trusted — the e2e waits for that before changing a folder, a user never could.
final class FolderSizeWatcher {
    /// What the callback needs; it runs on the stream's queue, so everything here is Sendable.
    fileprivate nonisolated final class Box: Sendable {
        let realRoot: String
        let root: String
        let measured: MeasuredFolders
        let deliver: @Sendable (_ folders: [URL]) -> Void
        init(realRoot: String, root: String, measured: MeasuredFolders, deliver: @escaping @Sendable (_ folders: [URL]) -> Void) {
            self.realRoot = realRoot
            self.root = root
            self.measured = measured
            self.deliver = deliver
        }
    }

    /// One watched root's stream. FSEvents calls talk to `fseventsd` and can take hundreds of milliseconds on a busy Mac, so the
    /// stream is made, started and torn down on the watcher's queue, never on the main thread.
    private nonisolated final class Stream: Sendable {
        /// When it was started; nil = not (yet) running.
        let startedAt = Mutex<TimeInterval?>(nil)
        /// Touched on the watcher's (serial) queue only.
        nonisolated(unsafe) var ref: FSEventStreamRef?
        nonisolated(unsafe) var box: Unmanaged<Box>?

        func start(root: String, box wrapped: Box, on queue: DispatchQueue) {
            let unmanaged = Unmanaged.passRetained(wrapped)
            var context = FSEventStreamContext(version: 0, info: unmanaged.toOpaque(), retain: nil, release: nil, copyDescription: nil)
            // file-level events: a file that grows reports itself (a folder-level stream only says a folder's entries changed)
            let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
            guard
                let created = FSEventStreamCreate(
                    kCFAllocatorDefault, folderSizeCallback, &context, [root] as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, flags)
            else {
                unmanaged.release()
                return
            }
            FSEventStreamSetDispatchQueue(created, queue)
            guard FSEventStreamStart(created) else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
                unmanaged.release()
                return
            }
            ref = created
            box = unmanaged
            startedAt.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        }

        /// On the queue, like the callback: no callback can be reading the box while it is released.
        func stop() {
            guard let running = ref else { return }
            FSEventStreamStop(running)
            FSEventStreamInvalidate(running)
            FSEventStreamRelease(running)
            box?.release()
            ref = nil
            box = nil
        }
    }

    /// How long a stream is blind after it starts (measured: FSEvents needs a few tenths of a second to be live).
    static let blindSeconds: TimeInterval = 0.7

    private var streams: [String: Stream] = [:]
    private let queue = DispatchQueue(label: "app.superexplorer.folder-size-watch", qos: .utility)
    private let measured: MeasuredFolders
    private let onChange: @MainActor (_ folders: [URL]) -> Void

    init(measured: MeasuredFolders, onChange: @escaping @MainActor (_ folders: [URL]) -> Void) {
        self.measured = measured
        self.onChange = onChange
    }

    /// The roots being watched (as the app spells them).
    var roots: [String] { streams.keys.sorted() }

    /// The roots whose stream has been running longer than `blindSeconds`.
    var liveRoots: [String] {
        let now = ProcessInfo.processInfo.systemUptime
        return streams.filter { entry in entry.value.startedAt.withLock { $0.map { now - $0 >= Self.blindSeconds } ?? false } }.keys.sorted()
    }

    /// Watch exactly these folders: streams for new ones start, streams for the ones that are not named any more stop.
    func setRoots(_ wanted: Set<String>) {
        for root in streams.keys where !wanted.contains(root) { stop(root) }
        for root in wanted where streams[root] == nil { start(root) }
    }

    private func start(_ root: String) {
        let real = URL(fileURLWithPath: root).realPath
        let handler = onChange
        let box = Box(realRoot: real, root: root, measured: measured) { folders in Task { @MainActor in handler(folders) } }
        let stream = Stream()
        streams[root] = stream
        let queue = queue
        queue.async { @Sendable in stream.start(root: real, box: box, on: queue) }
    }

    private func stop(_ root: String) {
        guard let stream = streams.removeValue(forKey: root) else { return }
        queue.async { @Sendable in stream.stop() }
    }

    func stopAll() { for root in Array(streams.keys) { stop(root) } }

    isolated deinit { stopAll() }
}

/// FSEvents callback (the watcher's queue): the measured folders something changed in, each once.
private nonisolated func folderSizeCallback(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info, count > 0 else { return }
    let box = Unmanaged<FolderSizeWatcher.Box>.fromOpaque(info).takeUnretainedValue()
    let list = unsafeBitCast(paths, to: CFArray.self) as? [String] ?? []
    var folders = Set<String>()
    var isLost = false
    let lost = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagRootChanged)
    let isFolder = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
    for (i, path) in list.enumerated() {
        let flag = i < count ? flags[i] : 0
        if flag & lost != 0 { isLost = true }
        // a file changed: its folder is where the size changed. A folder that was made / removed / renamed: its parent holds the entry,
        // and the folder itself is what changed too (the folder that was removed is gone; a made one is empty)
        folders.insert(PathUtil.parent(of: path))
        if flag & isFolder != 0 { folders.insert(path) }
    }
    let real = box.realRoot, root = box.root, inside = real + "/"
    let due = isLost
        ? box.measured.all(in: root)
        : box.measured.nearest(
            above: folders.lazy.map { path in
                if real == root { return path }
                if path == real { return root }
                return path.hasPrefix(inside) ? root + path.dropFirst(real.count) : path
            })
    if !due.isEmpty { box.deliver(due) }
}
