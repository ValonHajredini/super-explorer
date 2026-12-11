import AppKit
import SuperExplorerCore

// What other features may ask of a pane's list view — the seams N1 (scroll position on Back / Forward), F1 (rename in
// place, cut items dimmed) and the later preview / Quick Look stories use, so none of them reaches into the table.
// Documented in CLAUDE.md ("The list view").

/// Where a list is scrolled to, in terms that survive a re-listing: the entry at the top and how far its top edge is above the
/// top of the visible area. A plain pixel offset would land on other rows once files came or went.
struct ListScrollState: Equatable {
    /// The entry whose row is first on screen (`nil` for an empty list).
    var topEntry: URL?
    /// Points the top entry's row is scrolled past the top edge (0 = flush).
    var topOffset: CGFloat
    /// The raw vertical offset: used when `topEntry` is gone.
    var offsetY: CGFloat
}

/// One live list view. Get it with `ListViews.handle(for: paneID)` (`nil` while the pane shows another view).
@MainActor
protocol ListViewHandle: AnyObject {
    var paneID: PaneID { get }
    /// Read to remember where the list is scrolled; set to put it back (after Back / Forward, once the rows are there).
    var scrollState: ListScrollState { get set }
    /// Scroll the entry's row into view (nothing is selected).
    func reveal(_ url: URL)
    /// Put the entry's name into edit mode: the file name is selected without its extension, Return commits, Esc and
    /// clicking elsewhere cancel. `onCommit` gets the text the user typed (not trimmed, not validated: the rename is the
    /// caller's to do); it is not called when the name is unchanged or the edit is cancelled. Returns `false` if the entry
    /// is not in the list.
    @discardableResult
    func beginRename(_ url: URL, onCommit: @escaping (String) -> Void) -> Bool
    /// Show the rows again (their styles — see `ListViewHooks` — changed).
    func refreshRowStyles()
}

enum ListViews {
    private final class Box { weak var handle: (any ListViewHandle)?; init(_ h: any ListViewHandle) { handle = h } }
    private static var boxes: [PaneID: Box] = [:]

    static func handle(for pane: PaneID) -> (any ListViewHandle)? {
        boxes[pane]?.handle
    }

    static func register(_ handle: any ListViewHandle) { boxes[handle.paneID] = Box(handle) }

    static func unregister(_ handle: any ListViewHandle) {
        if boxes[handle.paneID]?.handle === handle { boxes[handle.paneID] = nil }
    }

    static var all: [any ListViewHandle] { boxes.values.compactMap(\.handle) }
}

// MARK: row styling

/// How a row is drawn beyond its data. A cut item is `dimmed` until it is pasted (F1).
struct ListRowStyle: Equatable {
    var dimmed = false
    /// How faded a dimmed row's cells are drawn (the selection highlight is the row's, so it stays).
    static let dimmedAlpha: CGFloat = 0.45
}

struct ListRowStyleContribution: Contribution {
    let id: String
    var order: Int = 100
    /// `nil` = leave the row as it is. Called for every row that scrolls into view, so keep it a dictionary lookup.
    var style: @MainActor (FileEntry) -> ListRowStyle?
}

final class ListViewHooks {
    static let shared = ListViewHooks()

    /// `ListViewHooks.shared.rowStyles.add(ListRowStyleContribution(id: "clipboard.cut", style: { … }))`; when what the style
    /// depends on changes, call `invalidateRowStyles()`.
    let rowStyles = ContributionList<ListRowStyleContribution>()

    func style(for entry: FileEntry) -> ListRowStyle {
        var result = ListRowStyle()
        for contribution in rowStyles.items {
            if let style = contribution.style(entry) { result.dimmed = result.dimmed || style.dimmed }
        }
        return result
    }

    /// Redraw the visible rows of every list (a clipboard changed, a cut was pasted).
    func invalidateRowStyles() {
        for handle in ListViews.all { handle.refreshRowStyles() }
    }
}
