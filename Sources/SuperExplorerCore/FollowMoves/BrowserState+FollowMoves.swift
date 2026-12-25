import Foundation

extension PaneState {
    /// The pane follows a move or rename: what it shows, every folder in its history, its selection and its range anchor point
    /// at the new place — and what the history remembers of each folder: what was selected in it and where it was scrolled (X28).
    /// `true` when anything changed. Never a navigation: the history keeps its shape (a folder that was renamed is the same
    /// folder), so Back and Forward still lead to it.
    @discardableResult
    mutating func followMoves(_ moves: PathMoveTable) -> Bool {
        var changed = false
        func follow(_ url: URL) -> URL {
            guard let place = moves.destination(of: url.path) else { return url }
            changed = true
            return PathUtil.url(place)
        }
        // (asked before every URL that is remembered is looked at: a folder may have been left with 100,000 files selected)
        for index in history.indices where moves.touches(folder: history[index].path) {
            historyMemory[index].selection = historyMemory[index].selection.map(follow)
            historyMemory[index].anchor = historyMemory[index].anchor.map(follow)
            if let row = historyMemory[index].scroll?.anchor { historyMemory[index].scroll?.anchor = follow(row) }
        }
        path = follow(path)
        history = history.map(follow)
        selection = selection.map(follow)
        anchor = anchor.map(follow)
        // (a terminal's own shell is where the pane is; the ones it was split into are where they are)
        if let split = terminalSplit { terminalSplit?.folders = split.folders.mapValues { follow(PathUtil.url($0)).path } }
        return changed
    }

    /// Items went to the Trash. A pane inside one (or showing one) goes to the folder that held the outermost trashed item
    /// instead of an error page — and a search it had open there ends, as any navigation ends one (S1); history entries inside a
    /// trashed folder are dropped (Back must not lead to a dead place); nobody keeps a trashed item selected. `true` when anything
    /// changed.
    @discardableResult
    mutating func followTrashed(_ trashed: TrashedPathTable) -> Bool {
        let before = self
        let landing = trashed.landing(of: path)
        selection.removeAll { trashed.holds($0.path) }
        if let anchor, trashed.holds(anchor.path) { self.anchor = selection.last }

        // history without the dead places; the current entry is the landing folder when the pane had to leave. What an entry remembers stays
        // with it (X28); of the landing folder nothing is known.
        var kept: [URL] = []
        var memory: [HistoryMemory] = []
        var index = 0
        for (i, entry) in history.enumerated() {
            let isCurrent = i == historyIndex
            let alive = !trashed.holds(entry.path)
            let shown = isCurrent ? (landing ?? entry) : (alive ? entry : nil)
            guard let shown else { continue }
            if kept.last == shown {
                if isCurrent { index = kept.count - 1 }  // two neighbours that became one place
                continue
            }
            kept.append(shown)
            var remembered = isCurrent && landing != nil ? HistoryMemory() : historyMemory[i]
            if !remembered.selection.isEmpty {
                remembered.selection.removeAll { trashed.holds($0.path) }
                if let anchor = remembered.anchor, !remembered.selection.contains(anchor) { remembered.anchor = remembered.selection.last }
            }
            memory.append(remembered)
            if isCurrent { index = kept.count - 1 }
        }
        if kept.isEmpty { kept = [landing ?? path]; memory = [HistoryMemory()]; index = 0 }
        history = kept
        historyMemory = memory
        historyIndex = min(index, kept.count - 1)
        path = kept[historyIndex]
        if landing != nil { search = nil }  // the folder it searched is gone: the pane shows where it landed, not hits of a dead place
        return self != before
    }
}

extension BrowserState {
    /// Every pane of every tab follows `moves` (see `PaneState.followMoves`); answers the panes that changed.
    @discardableResult
    public mutating func followMoves(_ moves: [PathMove]) -> [PaneID] { followMoves(PathMoveTable(moves)) }

    @discardableResult
    public mutating func followMoves(_ moves: PathMoveTable) -> [PaneID] {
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
        let trashed = TrashedPathTable(trashed)
        var changed: [PaneID] = []
        for id in tabs.flatMap(\.panes).map(\.id) {
            mutatePane(id) { pane in if pane.followTrashed(trashed) { changed.append(pane.id) } }
        }
        return changed
    }
}
