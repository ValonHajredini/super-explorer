import CoreServices
import Foundation
import SuperExplorerCore

/// One FSEvents stream on the folder an icon view shows, reporting which CHILD folders had something happen directly inside
/// them — the shared `DirectoryWatcher` filters those events out (a listing does not care), but the "N items" under a folder
/// tile does. Lives exactly as long as the icon view that owns it.
nonisolated final class ChildFolderWatcher {
    /// The callback's context (FSEvents' queue): only `Sendable` things.
    fileprivate final class Box: Sendable {
        let folder: String
        let deliver: @Sendable (Set<String>?) -> Void
        init(folder: String, deliver: @escaping @Sendable (Set<String>?) -> Void) {
            self.folder = folder
            self.deliver = deliver
        }
    }

    private var stream: FSEventStreamRef?
    private let box: Unmanaged<Box>
    private let queue = DispatchQueue(label: "app.superexplorer.fsevents.children", qos: .utility)

    /// `onStale` runs on the main actor with the names of the child folders to recount, or `nil` for "all of them".
    init?(folder: URL, onStale: @escaping @MainActor @Sendable (Set<String>?) -> Void) {
        let real = folder.realPath
        let box = Unmanaged.passRetained(
            Box(folder: real) { names in
                Task { @MainActor in onStale(names) }
            })
        self.box = box
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        guard
            let stream = FSEventStreamCreate(
                kCFAllocatorDefault, childFolderCallback, &context, [real] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
        else {
            box.release()
            return nil
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        box.release()
    }

    deinit { stop() }
}

private nonisolated func childFolderCallback(
    _ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?, _ count: Int,
    _ paths: UnsafeMutableRawPointer, _ flags: UnsafePointer<FSEventStreamEventFlags>,
    _ ids: UnsafePointer<FSEventStreamEventId>
) {
    guard let info else { return }
    let box = Unmanaged<ChildFolderWatcher.Box>.fromOpaque(info).takeUnretainedValue()
    let list = unsafeBitCast(paths, to: CFArray.self) as? [String] ?? []
    var mustScan = false
    for i in 0..<min(count, list.count) {
        let f = flags[i]
        if f & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0
            || f & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
        {
            mustScan = true
        }
    }
    let stale = ChildFolderChanges.staleChildren(folder: box.folder, paths: list, mustScanEverything: mustScan)
    if let stale, stale.isEmpty { return }
    box.deliver(stale)
}
