import Foundation

/// A terminal is a pane whose `viewMode` is `PaneViewMode.terminal` (TM1, Hap's E19.1): the pane's `path` is the folder its
/// shell is in. Such a pane shows no files, so whatever asks "the pane" to show files means a file pane beside it.
public enum PaneViewMode {
    public static let terminal = "terminal"
}

extension PaneState {
    /// Does the pane show a folder's files? A terminal does not.
    public var listsFolder: Bool { viewMode != PaneViewMode.terminal }

    /// A terminal in `folder`, under the id of the pane it takes the place of (or a new one).
    public static func terminal(
        in folder: URL, id: PaneID = PaneID(), sort: SortSpec = .default, showHidden: Bool = false, partner: PaneID? = nil
    ) -> PaneState {
        var pane = PaneState(id: id, path: folder, viewMode: PaneViewMode.terminal, sort: sort, showHidden: showHidden)
        pane.partner = partner
        return pane
    }
}

extension TabState {
    public var terminalPanes: [PaneState] { panes.filter { !$0.listsFolder } }
    public var filePanes: [PaneState] { panes.filter(\.listsFolder) }
    public var hasTerminal: Bool { panes.contains { !$0.listsFolder } }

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

    /// Put a terminal in `folder` for the pane `origin` and make it the active pane. A terminal is never replaced (its shell may
    /// be running something), nor is a file pane that has a terminal, and the pane the request comes from keeps what it shows:
    /// 1. one pane → Split Right, the new pane is the terminal;
    /// 2. else the file pane next to `origin` turns into the terminal (as long as another file pane stays);
    /// 3. else the tab grows by a pane, while there are fewer than four;
    /// 4. else the nearest terminal is the answer.
    /// `newPane` ("Open Terminal in New Pane") grows the tab before it takes a file pane's place.
    mutating func placeTerminal(in folder: URL, from origin: PaneID, newPane: Bool = false) -> (id: PaneID, change: PaneChange)? {
        let origin = panes.contains { $0.id == origin } ? origin : activePaneID
        guard let source = panes.first(where: { $0.id == origin }) else { return nil }
        let partner = partner(forTerminalFrom: origin)
        if panes.count > 1, !(newPane && panes.count < 4) {
            let taken = followedPanes.union(partner.map { [$0] } ?? [])
            let spare = neighbours(of: origin).first { id in
                panes.contains { $0.id == id && $0.listsFolder } && filePanes.count > 1 && !taken.contains(id)
            }
            if let spare, let at = panes.firstIndex(where: { $0.id == spare }) {
                panes[at] = .terminal(in: folder, id: spare, sort: panes[at].sort, showHidden: panes[at].showHidden, partner: partner)
                activePaneID = spare
                return (spare, PaneChange())
            }
        }
        if panes.count < 4 {
            let pane = PaneState.terminal(in: folder, sort: source.sort, showHidden: source.showHidden, partner: partner)
            panes.append(pane)
            layout = panes.count == 2 ? .right : .quad
            activePaneID = pane.id
            return (pane.id, PaneChange(added: [pane.id], removed: []))
        }
        guard let nearest = neighbours(of: origin).first(where: { id in terminalPanes.contains { $0.id == id } }) else { return nil }
        activePaneID = nearest
        return (nearest, PaneChange())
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
    public mutating func openTerminal(in folder: URL, from origin: PaneID) -> (id: PaneID, change: TabState.PaneChange)? {
        guard let tab = tab(containing: origin) else { return nil }
        if let there = terminal(in: folder, near: origin) {
            activatePane(there)
            return (there, TabState.PaneChange())
        }
        var result: (id: PaneID, change: TabState.PaneChange)?
        mutateTab(tab.id) { result = $0.placeTerminal(in: folder, from: origin) }
        return result
    }

    /// "Open Terminal in New Pane": always another terminal, while the tab has room for one.
    public mutating func openNewTerminal(in folder: URL, from origin: PaneID) -> (id: PaneID, change: TabState.PaneChange)? {
        guard let tab = tab(containing: origin) else { return nil }
        var result: (id: PaneID, change: TabState.PaneChange)?
        mutateTab(tab.id) { result = $0.placeTerminal(in: folder, from: origin, newPane: true) }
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
        guard let pane = pane(id), !pane.listsFolder, let tab = tab(containing: id) else { return nil }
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
            guard !pane.listsFolder else { return }
            pane.navigate(to: folder, replace: true)
        }
    }
}
