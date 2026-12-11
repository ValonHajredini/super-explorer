import Foundation

extension PaneState {
    /// The pane follows a move or rename: what it shows, every folder in its history, its selection and its range anchor point
    /// at the new place. `true` when anything changed. Never a navigation: the history keeps its shape (a folder that was renamed
    /// is the same folder), so Back and Forward still lead to it.
    @discardableResult
    mutating func followMoves(_ moves: [PathMove]) -> Bool {
        var changed = false
        func follow(_ url: URL) -> URL {
            let next = PathRebase.rebase(url, moves)
            if next != url { changed = true }
            return next
        }
        path = follow(path)
        history = history.map(follow)
        selection = selection.map(follow)
        anchor = anchor.map(follow)
        return changed
    }

    /// Items went to the Trash. A pane inside one (or showing one) goes to the folder that held the outermost trashed item
    /// instead of an error page — and a search it had open there ends, as any navigation ends one (S1); history entries inside a
    /// trashed folder are dropped (Back must not lead to a dead place); nobody keeps a trashed item selected. `true` when anything
    /// changed.
    @discardableResult
    mutating func followTrashed(_ trashed: [URL]) -> Bool {
        let before = self
        let landing = PathRebase.landing(of: path, trashed: trashed)
        selection = PathRebase.withoutTrashed(selection, trashed: trashed)
        if let anchor, PathRebase.landing(of: anchor, trashed: trashed) != nil { self.anchor = selection.last }

        // history without the dead places; the current entry is the landing folder when the pane had to leave
        var kept: [URL] = []
        var index = 0
        for (i, entry) in history.enumerated() {
            let isCurrent = i == historyIndex
            let alive = PathRebase.landing(of: entry, trashed: trashed) == nil
            let shown = isCurrent ? (landing ?? entry) : (alive ? entry : nil)
            guard let shown else { continue }
            if kept.last == shown {
                if isCurrent { index = kept.count - 1 }  // two neighbours that became one place
                continue
            }
            kept.append(shown)
            if isCurrent { index = kept.count - 1 }
        }
        if kept.isEmpty { kept = [landing ?? path]; index = 0 }
        history = kept
        historyIndex = min(index, kept.count - 1)
        path = kept[historyIndex]
        if landing != nil { search = nil }  // the folder it searched is gone: the pane shows where it landed, not hits of a dead place
        return self != before
    }
}

extension BrowserState {
    /// Every pane of every tab follows `moves` (see `PaneState.followMoves`); answers the panes that changed.
    @discardableResult
    public mutating func followMoves(_ moves: [PathMove]) -> [PaneID] {
        guard !moves.isEmpty else { return [] }
        var changed: [PaneID] = []
        for id in tabs.flatMap(\.panes).map(\.id) {
            mutatePane(id) { pane in if pane.followMoves(moves) { changed.append(pane.id) } }
        }
        return changed
    }

    /// Every pane inside a trashed folder goes to the folder above it (see `PaneState.followTrashed`); answers the panes that changed.
    @discardableResult
    public mutating func followTrashed(_ trashed: [URL]) -> [PaneID] {
        guard !trashed.isEmpty else { return [] }
        var changed: [PaneID] = []
        for id in tabs.flatMap(\.panes).map(\.id) {
            mutatePane(id) { pane in if pane.followTrashed(trashed) { changed.append(pane.id) } }
        }
        return changed
    }
}
