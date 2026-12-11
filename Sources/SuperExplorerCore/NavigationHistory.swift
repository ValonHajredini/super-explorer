import Foundation

/// Where a view was scrolled to when a folder was left, so Back / Forward bring it back at the place it was left (Finder,
/// Hap's P3 scroll memory). Opaque to everyone but the view that wrote it: the anchor is the first row in view, so a
/// listing that grew or shrank in the meantime does not move what the user was looking at.
public struct ScrollState: Sendable, Equatable {
    /// The view that wrote it (`"list"`, `"icon"`…): an anchor's offset only means something to the same view.
    public var viewMode: String
    /// The entry in the top row (the first one still in view).
    public var anchor: URL?
    /// How far the top of the anchor's row lies below the top edge of the visible area, in points (≤ 0 while the row is
    /// scrolled partly out of view).
    public var offset: Double
    /// The raw content offset: used when the anchor is no longer in the listing.
    public var y: Double

    public init(viewMode: String, anchor: URL?, offset: Double, y: Double) {
        self.viewMode = viewMode
        self.anchor = anchor
        self.offset = offset
        self.y = y
    }
}

/// What a history entry remembers from the moment it was left.
public struct HistoryMemory: Sendable, Equatable {
    public var selection: [URL]
    public var anchor: URL?
    public var scroll: ScrollState?

    public init(selection: [URL] = [], anchor: URL? = nil, scroll: ScrollState? = nil) {
        self.selection = selection
        self.anchor = anchor
        self.scroll = scroll
    }
}

/// One line of a Back / Forward button's menu.
public struct HistoryItem: Sendable, Equatable {
    /// Its position in `PaneState.history` (what `go(to:)` takes).
    public let index: Int
    public let url: URL

    public init(index: Int, url: URL) {
        self.index = index
        self.url = url
    }
}

extension PaneState {
    /// The oldest entries are dropped past this many (Hap's `HISTORY_LIMIT`).
    public static let historyLimit = 200
    /// A Back / Forward menu lists this many entries at most.
    public static let historyMenuLimit = 20

    /// The folders Back would walk through, nearest first (the Back button's menu).
    public func backItems(limit: Int = PaneState.historyMenuLimit) -> [HistoryItem] {
        guard historyIndex > 0 else { return [] }
        return (0..<historyIndex).reversed().prefix(limit).map { HistoryItem(index: $0, url: history[$0]) }
    }

    /// The folders Forward would walk through, nearest first (the Forward button's menu).
    public func forwardItems(limit: Int = PaneState.historyMenuLimit) -> [HistoryItem] {
        guard historyIndex < history.count - 1 else { return [] }
        return ((historyIndex + 1)..<history.count).prefix(limit).map { HistoryItem(index: $0, url: history[$0]) }
    }
}

extension BrowserState {
    /// Walk the pane's history to entry `index` (a Back / Forward menu pick).
    @discardableResult
    public mutating func go(_ id: PaneID, toHistory index: Int) -> Bool {
        var changed = false
        mutatePane(id) { changed = $0.go(to: index) }
        return changed
    }

    /// The scroll position the pane's view reports for the entry about to be left.
    public mutating func recordScroll(_ id: PaneID, _ scroll: ScrollState?) {
        mutatePane(id) { $0.recordScroll(scroll) }
    }
}
