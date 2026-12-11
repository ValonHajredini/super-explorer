import Foundation

/// The view's half of "Back and Forward bring a folder back at the place it was left" (Hap's P3 scroll memory). A pane view
/// keeps one of these, tells it about every update from the model, and applies what it hands back once the folder's rows
/// are in — a folder listed from the cache has them at once, a folder read from disk a moment later.
///
///     restoration.folderChanged(to: pane.path, remembered: pane.rememberedScroll, viewMode: "list")
///     … reload the rows …
///     if let step = restoration.settle(rowsAreIn: …) { /* .state(s): scroll back to s · .top: top, then reveal the selection */ }
public struct ScrollRestoration: Sendable {
    public enum Pending: Equatable, Sendable {
        /// A folder the pane did not leave scrolled (a fresh one, or Up): start at the top, then show the selection.
        case top
        /// Scroll back to where the view left the folder.
        case state(ScrollState)
    }

    private var folder: URL?
    public private(set) var pending: Pending?

    public init() {}

    /// A restore is waiting for the rows: the view must not scroll the selection into view meanwhile.
    public var isPending: Bool { pending != nil }

    /// Tell it which folder the pane shows now. The first call, and every change of folder, starts a restore: the position
    /// the pane remembered when `viewMode` wrote it, else the top. The same folder again changes nothing.
    public mutating func folderChanged(to path: URL, remembered: ScrollState?, viewMode: String) {
        guard path != folder else { return }
        folder = path
        if let remembered, remembered.viewMode == viewMode {
            pending = .state(remembered)
        } else {
            pending = .top
        }
    }

    /// The step to take now, once: `nil` while the rows are not in yet (the restore waits) or when nothing is pending.
    public mutating func settle(rowsAreIn: Bool) -> Pending? {
        guard rowsAreIn, let step = pending else { return nil }
        pending = nil
        return step
    }
}
