import CoreServices
import Foundation

/// Tells the store which folders had something happen inside them: one FSEvents stream per folder it is asked to watch (a pane's folder —
/// FSEvents is recursive, so every folder that is measured on that pane's behalf is below it). Events are coalesced over half a second,
/// reduced to the set of folders where something changed (a file written, created, removed or renamed: its folder), mapped back to the
/// spelling the app uses for the root (`/tmp/x` — FSEvents says `/private/tmp/x`) and handed over as one batch.
///
/// A brand-new stream is blind for a moment ("a stream that never started"): `liveRoots` lists the streams that have been running long
/// enough to be trusted — the e2e waits for that before changing a folder, a user never could.
final class FolderSizeWatcher {
    /// What the callback needs; it runs on the stream's queue, so everything here is Sendable.
    fileprivate nonisolated final class Box: Sendable {
        let realRoot: String
        let root: String
        let deliver: @Sendable (_ folders: [String], _ rescan: Bool) -> Void
        init(realRoot: String, root: String, deliver: @escaping @Sendable (_ folders: [String], _ rescan: Bool) -> Void) {
            self.realRoot = realRoot
            self.root = root
            self.deliver = deliver
        }
    }

    private struct Stream {
        let ref: FSEventStreamRef
        let box: Unmanaged<Box>
        let startedAt: TimeInterval
        let started: Bool
    }

    /// How long a stream is blind after it starts (measured: FSEvents needs a few tenths of a second to be live).
    static let blindSeconds: TimeInterval = 0.7

    private var streams: [String: Stream] = [:]
    private let queue = DispatchQueue(label: "app.superexplorer.folder-size-watch", qos: .utility)
    private let onChange: @MainActor (_ folders: [URL], _ rescan: URL?) -> Void

    init(onChange: @escaping @MainActor (_ folders: [URL], _ rescan: URL?) -> Void) {
        self.onChange = onChange
    }

    /// The roots being watched (as the app spells them).
    var roots: [String] { streams.keys.sorted() }

    /// The roots whose stream has been running longer than `blindSeconds`.
    var liveRoots: [String] {
        let now = ProcessInfo.processInfo.systemUptime
        return streams.filter { $0.value.started && now - $0.value.startedAt >= Self.blindSeconds }.keys.sorted()
    }

    /// Watch exactly these folders: streams for new ones start, streams for the ones that are not named any more stop.
    func setRoots(_ wanted: Set<String>) {
        for root in streams.keys where !wanted.contains(root) { stop(root) }
        for root in wanted where streams[root] == nil { start(root) }
    }

    private func start(_ root: String) {
        let url = URL(fileURLWithPath: root)
        let real = url.realPath
        let handler = onChange
        let box = Box(realRoot: real, root: root) { folders, rescan in
            Task { @MainActor in
                handler(folders.map { URL(fileURLWithPath: $0) }, rescan ? URL(fileURLWithPath: root) : nil)
            }
        }
        let unmanaged = Unmanaged.passRetained(box)
        var context = FSEventStreamContext(version: 0, info: unmanaged.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        // file-level events: a file that grows reports itself (a folder-level stream only says a folder's entries changed)
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard
            let ref = FSEventStreamCreate(
                kCFAllocatorDefault, folderSizeCallback, &context, [real] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, flags)
        else {
            unmanaged.release()
            return
        }
        FSEventStreamSetDispatchQueue(ref, queue)
        let started = FSEventStreamStart(ref)
        streams[root] = Stream(ref: ref, box: unmanaged, startedAt: ProcessInfo.processInfo.systemUptime, started: started)
    }

    private func stop(_ root: String) {
        guard let stream = streams.removeValue(forKey: root) else { return }
        if stream.started { FSEventStreamStop(stream.ref) }
        FSEventStreamInvalidate(stream.ref)
        FSEventStreamRelease(stream.ref)
        // the callback may be running right now and read the box: release it on the (serial) queue, after that callback
        let box = stream.box
        queue.async { box.release() }
    }

    func stopAll() { for root in Array(streams.keys) { stop(root) } }

    isolated deinit { stopAll() }
}

/// FSEvents callback (the watcher's queue): the folders something changed in, as a unique list.
private nonisolated func folderSizeCallback(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info, count > 0 else { return }
    let box = Unmanaged<FolderSizeWatcher.Box>.fromOpaque(info).takeUnretainedValue()
    let list = unsafeBitCast(paths, to: CFArray.self) as? [String] ?? []
    var folders = Set<String>()
    var rescan = false
    let lost = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagRootChanged)
    let isFolder = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
    for (i, path) in list.enumerated() {
        let flag = i < count ? flags[i] : 0
        if flag & lost != 0 { rescan = true }
        // a file changed: its folder is where the size changed. A folder that was made / removed / renamed: its parent holds the entry,
        // and the folder itself is what changed too (the folder that was removed is gone; a made one is empty)
        folders.insert(parentPath(of: path))
        if flag & isFolder != 0 { folders.insert(path) }
        if folders.count > 4_000 {
            rescan = true
            break
        }
    }
    let real = box.realRoot, root = box.root
    let mapped = folders.map { path -> String in
        if path == real { return root }
        if path.hasPrefix(real + "/") { return root + path.dropFirst(real.count) }
        return path
    }
    box.deliver(rescan ? [] : mapped, rescan)
}

private nonisolated func parentPath(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return path }
    let parent = String(path[..<slash])
    return parent.isEmpty ? "/" : parent
}
