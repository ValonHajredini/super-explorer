import AppKit
import SuperExplorerCore

/// A view that shows folder icons (X16): the list, the icon grid, the columns, the gallery, the search results, the preview card.
/// It tells `FolderIcons` which folders it lists (so one watcher per listed folder keeps the paper sheet right when something is
/// put into a child folder), takes part in redrawing when better icons arrive, and names the folder icons it shows (tests).
@MainActor
protocol FolderIconSurface: AnyObject {
    /// The folders whose CHILD FOLDERS this view lists, to watch for changes inside those children. The icon grid watches its own
    /// (`ChildFolderWatcher` already runs for its item counts) and returns `[]` here, reporting what it hears through
    /// `FolderIcons.childrenChanged`.
    var folderIconParents: [URL] { get }
    /// The folder icons this view draws right now (the rows / tiles on screen): the path and the picture the row or tile holds, so a
    /// test sees what the user sees, not what the cache knows.
    var shownFolderIcons: [(path: String, image: NSImage?)] { get }
    /// The size in points those icons are drawn at (the test driver samples the picture of that size).
    var folderIconPoints: CGFloat { get }
    /// Better icons arrived for these folders: redraw the rows / tiles that show them, in place (no reload of the view).
    func folderIconsChanged(_ paths: Set<String>)
}

/// Every live `FolderIconSurface` (weakly), the redrawing when `FolderIcons.didChange`, and the watchers.
///
/// **Watchers.** A folder's direct-children FSEvents stream does not report a change INSIDE a child folder (the directory service
/// filters to direct children), yet that is exactly what makes a child's paper sheet appear or go. So each folder a surface lists gets
/// ONE `ChildFolderWatcher` (the stream V1's icon grid runs for its item counts), shared by every surface that lists the folder and
/// stopped when none does — one stream per listed folder, never one per child. The set is recomputed from the live surfaces a moment
/// after icons were last asked for (a navigation asks for new ones) and when a window closes.
@MainActor
final class FolderIconSurfaces {
    static let shared = FolderIconSurfaces()

    private final class Box {
        weak var surface: (any FolderIconSurface)?
        init(_ surface: any FolderIconSurface) { self.surface = surface }
    }

    private var boxes: [Box] = []
    private var watchers: [String: ChildFolderWatcher] = [:]
    private var recomputeScheduled = false
    private(set) var watchersStarted = 0
    private(set) var repaints = 0

    private init() {
        NotificationCenter.default.addObserver(forName: FolderIcons.didChange, object: nil, queue: .main) { note in
            let paths = note.userInfo?["paths"] as? Set<String> ?? []
            MainActor.assumeIsolated { FolderIconSurfaces.shared.repaint(paths) }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FolderIconSurfaces.shared.scheduleRecompute() }
        }
    }

    func register(_ surface: any FolderIconSurface) {
        boxes.removeAll { $0.surface == nil }
        guard !boxes.contains(where: { $0.surface === surface }) else { return }
        boxes.append(Box(surface))
        scheduleRecompute()
    }

    var surfaces: [any FolderIconSurface] { boxes.compactMap(\.surface) }

    private func repaint(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        repaints += 1
        for surface in surfaces { surface.folderIconsChanged(paths) }
    }

    /// `FolderIcons` was asked for an icon: a navigation shows new folders, so the watchers are looked at again shortly.
    func demandSeen() { scheduleRecompute() }

    private func scheduleRecompute() {
        guard !recomputeScheduled else { return }
        recomputeScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.recomputeScheduled = false
            self?.recompute()
        }
    }

    private func recompute() {
        boxes.removeAll { $0.surface == nil }
        var wanted: [String: URL] = [:]
        for surface in surfaces {
            for folder in surface.folderIconParents { wanted[folder.path] = folder }
        }
        for (path, watcher) in watchers where wanted[path] == nil {
            watcher.stop()
            watchers[path] = nil
        }
        for (path, folder) in wanted where watchers[path] == nil {
            watchers[path] = ChildFolderWatcher(folder: folder) { names in
                FolderIcons.shared.childrenChanged(in: folder, names: names)
            }
            if watchers[path] != nil {
                watchersStarted += 1
                // a stream is blind until it is live: look once more, by modification time, at what happened before it was
                Task {
                    try? await Task.sleep(for: .milliseconds(DirectoryVerify.delayMilliseconds + 100))
                    FolderIcons.shared.verifyChildren(of: folder)
                }
            }
        }
    }

    var watchedFolders: [String] { watchers.keys.sorted() }

    /// Test seam: run the recompute now.
    func recomputeNow() { recompute() }
}
