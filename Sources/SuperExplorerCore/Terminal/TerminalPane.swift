import Foundation

/// A terminal is a pane whose `viewMode` is `PaneViewMode.terminal` (TM1, Hap's E19.1): the pane's `path` is the folder its
/// shell is in. Such a pane shows no files, so whatever asks "the pane" to show files means a file pane beside it.
public enum PaneViewMode {
    public static let terminal = "terminal"
    /// NB1: the Super Drop map. The pane's `path` is only a folder to fall back to; the pane shows computers, not files.
    public static let superDrop = "superdrop"
}

extension PaneState {
    /// Is the pane a terminal (TM1)?
    public var isTerminal: Bool { viewMode == PaneViewMode.terminal }

    /// Does the pane show the Super Drop map (NB1)?
    public var isSuperDrop: Bool { viewMode == PaneViewMode.superDrop }

    /// Does the pane show a folder's files? A terminal and the Super Drop map do not.
    public var listsFolder: Bool { !isTerminal && !isSuperDrop }

    /// A terminal in `folder` (a new pane's id unless `id` is given).
    public static func terminal(
        in folder: URL, id: PaneID = PaneID(), sort: SortSpec = .default, showHidden: Bool = false, partner: PaneID? = nil
    ) -> PaneState {
        var pane = PaneState(id: id, path: folder, viewMode: PaneViewMode.terminal, sort: sort, showHidden: showHidden)
        pane.partner = partner
        return pane
    }
}

/// What asking for a terminal came to (`TabState.placeTerminal`, TM4).
public struct TerminalPlacement {
    public enum Outcome: Equatable, Sendable {
        /// `id` is a terminal pane to show: new (its `change.added`) or an existing one that was activated.
        case pane
        /// The tab is full: `id` is the terminal pane (now active) that should get a new shell in the requested folder.
        case shell
        /// Four file panes and no terminal: nothing was done and nothing may be replaced.
        case noRoom
    }

    public var id: PaneID
    public var change: TabState.PaneChange
    public var outcome: Outcome
}

extension TabState {
    public var terminalPanes: [PaneState] { panes.filter { $0.isTerminal } }
    public var filePanes: [PaneState] { panes.filter(\.listsFolder) }
    public var hasTerminal: Bool { panes.contains { $0.isTerminal } }

    /// The file pane that belongs to `id`: itself when it lists files, else the one a terminal follows (`followTarget`), else the
    /// nearest one before it (left / above), else the first one after. `nil` when the tab has no file pane.
    public func filePane(near id: PaneID) -> PaneID? {
        guard let at = panes.firstIndex(where: { $0.id == id }) else { return filePanes.first?.id }
        if panes[at].listsFolder { return id }
        if let followed = followTarget(of: id) { return followed }
        for i in stride(from: at - 1, through: 0, by: -1) where panes[i].listsFolder { return panes[i].id }
        return panes[(at + 1)...].first(where: \.listsFolder)?.id
    }

    /// The other panes, the ones next to `id` first: the one on its right, the one below, then the rest closest-first
    /// (the later pane on a tie).
    func neighbours(of id: PaneID) -> [PaneID] {
        let rows = shape.rows
        guard let at = panes.firstIndex(where: { $0.id == id }),
            let row = rows.firstIndex(where: { $0.contains(id) }), let column = rows[row].firstIndex(of: id)
        else { return [] }
        var first: [PaneID] = []
        if column + 1 < rows[row].count { first.append(rows[row][column + 1]) }
        if row + 1 < rows.count { first.append(rows[row + 1][min(column, rows[row + 1].count - 1)]) }
        let rest = panes.indices.filter { $0 != at && !first.contains(panes[$0].id) }
            .sorted { a, b in abs(a - at) != abs(b - at) ? abs(a - at) < abs(b - at) : a > b }
            .map { panes[$0].id }
        return first + rest
    }

    /// The terminal that ⌃` goes to from `id`: the one next to it.
    public func nearestTerminal(to id: PaneID) -> PaneID? {
        let terminals = Set(terminalPanes.map(\.id))
        return neighbours(of: id).first(where: terminals.contains)
    }

    /// Put a terminal in `folder` for the pane `origin` (TM4). **No file pane is ever replaced, moved or given another folder or view:**
    /// 1. one pane → Split Right, the new pane is the terminal;
    /// 2. fewer than four panes → the tab grows by one pane for the terminal (two panes become the grid of three — the two stay on top in
    ///    their order, the terminal spans the bottom — three become four), and it becomes the active pane;
    /// 3. four panes, a terminal among them → no pane is made: the nearest terminal pane (`origin` itself when that is one) becomes the
    ///    active pane and `.shell` says it should get a new shell started in `folder` (a TM3 split the caller makes, because only the
    ///    caller knows how much room the focused shell has; when that split is refused the terminal is simply the active pane);
    /// 4. four file panes, no terminal → `.noRoom`, nothing changes.
    mutating func placeTerminal(in folder: URL, from origin: PaneID) -> TerminalPlacement? {
        let origin = panes.contains { $0.id == origin } ? origin : activePaneID
        guard let source = panes.first(where: { $0.id == origin }) else { return nil }
        if panes.count < 4 {
            let pane = PaneState.terminal(
                in: folder, sort: source.sort, showHidden: source.showHidden, partner: partner(forTerminalFrom: origin))
            panes.append(pane)
            layout = panes.count == 2 ? .right : .quad
            activePaneID = pane.id
            return TerminalPlacement(id: pane.id, change: PaneChange(added: [pane.id], removed: []), outcome: .pane)
        }
        guard let terminal = source.isTerminal ? origin : nearestTerminal(to: origin) else {
            return TerminalPlacement(id: origin, change: PaneChange(), outcome: .noRoom)
        }
        activePaneID = terminal
        return TerminalPlacement(id: terminal, change: PaneChange(), outcome: .shell)
    }

    /// The file pane to show files in when `id` is asked to: `id` itself, else the file pane beside the terminal (made to its
    /// left when the tab has only terminals). It becomes the active pane. `nil` = four terminals, nowhere to show a folder.
    mutating func revealFilePane(near id: PaneID, at folder: URL? = nil) -> (id: PaneID, change: PaneChange)? {
        if let found = filePane(near: id) {
            activePaneID = found
            return (found, PaneChange())
        }
        guard panes.count < 4, let at = panes.firstIndex(where: { $0.id == id }) else { return nil }
        let terminal = panes[at]
        let pane = PaneState(path: folder ?? terminal.path, sort: terminal.sort, showHidden: terminal.showHidden)
        panes.insert(pane, at: at)
        layout = panes.count == 2 ? .right : .quad
        activePaneID = pane.id
        return (pane.id, PaneChange(added: [pane.id], removed: []))
    }
}

extension BrowserState {
    /// The terminal of the tab that is already in `folder`.
    public func terminal(in folder: URL, near id: PaneID) -> PaneID? {
        tab(containing: id)?.terminalPanes.first { $0.path == folder.fileNormalized }?.id
    }

    /// "Open Terminal Here" on `folder`: a terminal that is already there is activated, else one is placed
    /// (`TabState.placeTerminal`).
    public mutating func openTerminal(in folder: URL, from origin: PaneID) -> TerminalPlacement? {
        guard let tab = tab(containing: origin) else { return nil }
        if let there = terminal(in: folder, near: origin) {
            activatePane(there)
            return TerminalPlacement(id: there, change: TabState.PaneChange(), outcome: .pane)
        }
        var result: TerminalPlacement?
        mutateTab(tab.id) { result = $0.placeTerminal(in: folder, from: origin) }
        return result
    }

    /// "Open Terminal in New Pane": always another terminal, even in a folder that has one: a new pane while the tab has room for
    /// one, else a new shell in the nearest terminal (`TabState.placeTerminal`).
    public mutating func openNewTerminal(in folder: URL, from origin: PaneID) -> TerminalPlacement? {
        guard let tab = tab(containing: origin) else { return nil }
        var result: TerminalPlacement?
        mutateTab(tab.id) { result = $0.placeTerminal(in: folder, from: origin) }
        return result
    }

    /// The pane that answers when `id` is asked to show files (`TabState.revealFilePane`).
    public mutating func revealFilePane(near id: PaneID, at folder: URL? = nil) -> (id: PaneID, change: TabState.PaneChange)? {
        guard let tab = tab(containing: id) else { return nil }
        var result: (id: PaneID, change: TabState.PaneChange)?
        mutateTab(tab.id) { result = $0.revealFilePane(near: id, at: folder) }
        return result
    }

    /// The terminal's shell ended or its ✕ was pressed: the pane goes away; a terminal that is the only pane turns back into
    /// the list of its folder.
    public mutating func closeTerminal(_ id: PaneID) -> TabState.PaneChange? {
        guard let pane = pane(id), pane.isTerminal, let tab = tab(containing: id) else { return nil }
        if tab.panes.count > 1 { return closePane(id) }
        mutatePane(id) {
            $0.viewMode = "list"
            $0.terminalSplit = nil  // its shells end with it
        }
        return TabState.PaneChange()
    }

    /// The shell went to another folder: the terminal pane says so. No history — a terminal has none.
    public mutating func setTerminalFolder(_ id: PaneID, _ folder: URL) {
        mutatePane(id) { pane in
            guard pane.isTerminal else { return }
            pane.navigate(to: folder, replace: true)
        }
    }
}
