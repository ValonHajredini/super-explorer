import AppKit
import SuperExplorerCore

// What other features may ask of a pane's list view — the seams N1 (scroll position on Back / Forward), F1 (cut items
// dimmed), T1 (tag dots, the Tags column) and the later preview / Quick Look stories use, so none of them reaches into the
// table. Documented in CLAUDE.md ("The list view"). Rename in place is NOT here: there is one seam for it, F1's
// `RenameableContent.beginRename(_:)` (`Features/FileOps/RenameSeam.swift`), which `ListViewController` conforms to.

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
    /// Apply the row styles again (what they depend on changed — see `ListViewHooks`). In place: no reload.
    func refreshRowStyles()
    /// The entries whose rows are on screen right now, top first (FS1 measures the folders the user is looking at). Say when this
    /// changes with `ListViewHooks.visibleRowsDidChange`.
    func visibleEntries() -> [FileEntry]
    /// The rows (indexes into the pane's displayed entries) that are on screen.
    func visibleRows() -> Range<Int>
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

/// How a row is drawn beyond its data: a cut item is `dimmed` until it is pasted (F1); an item's tag dots are a
/// `nameAccessory` and its tag names the text of the Tags column (T1).
struct ListRowStyle: Equatable {
    var dimmed = false
    /// A small image at the trailing edge of the name cell — where Finder's list draws an item's tag dots. Drawn at its own
    /// size (keep it within the row: 16 pt high at most), never scaled; the name is cut off before it.
    var nameAccessory: NSImage?
    /// What VoiceOver says for the accessory ("Red, Work"); it is added to the row's name cell.
    var nameAccessoryLabel: String?
    /// The text of a column the entry itself has no data for — `[.tags: "Red, Work"]`. Wins over the list's own text for that
    /// column, so it can also correct one (a folder's measured size).
    var columnText: [ListColumnID: String] = [:]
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

    /// Posted (main thread) when the rows on screen may have changed — the list scrolled, was resized, or was given other entries;
    /// `userInfo["pane"]` is the pane's `PaneID`. Cheap to post: observers coalesce.
    static let visibleRowsDidChange = Notification.Name("SuperExplorer.ListView.visibleRowsDidChange")
    static let paneKey = "pane"

    /// `ListViewHooks.shared.rowStyles.add(ListRowStyleContribution(id: "clipboard.cut", style: { … }))`; when what the style
    /// depends on changes, call `invalidateRowStyles()`.
    let rowStyles = ContributionList<ListRowStyleContribution>()

    func style(for entry: FileEntry) -> ListRowStyle {
        var result = ListRowStyle()
        // contributions in `order`: any may dim; a later accessory / column text replaces an earlier one
        for contribution in rowStyles.items {
            guard let style = contribution.style(entry) else { continue }
            result.dimmed = result.dimmed || style.dimmed
            if let image = style.nameAccessory {
                result.nameAccessory = image
                result.nameAccessoryLabel = style.nameAccessoryLabel
            }
            if !style.columnText.isEmpty { result.columnText.merge(style.columnText) { _, later in later } }
        }
        return result
    }

    /// Restyle the rows of every list, in place (a clipboard changed, a cut was pasted, a tag was added).
    func invalidateRowStyles() {
        for handle in ListViews.all { handle.refreshRowStyles() }
    }
}
