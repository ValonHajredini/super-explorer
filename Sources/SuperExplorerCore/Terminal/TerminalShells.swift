import Foundation

// The shells of a terminal pane (TM3): what the pane's `terminalSplit` says, and the changes the user makes — split a shell, close
// one, move the keyboard, set a divider. Pure value rules, unit-tested in `TerminalSplitTests`.

/// What closing one shell of a terminal pane did.
public enum TerminalShellClosed: Equatable, Sendable {
    /// There is no such shell in a terminal pane: nothing changed.
    case none
    /// The shell's room went to its sibling. `promoted` is the shell that became the pane's primary shell when the closed one was
    /// (its folder is the pane's `path` now, and it is the one that follows the file pane).
    case shell(promoted: TerminalShellID?)
    /// It was the pane's last shell: the pane closed as `closeTerminal` does (TM1).
    case pane(TabState.PaneChange)
}

extension PaneState {
    /// The pane's own shell — the one that follows the file pane beside it (TM2) and whose folder is `path`. The shell with the pane's
    /// id until it is closed while others live.
    public var primaryShell: TerminalShellID { terminalSplit?.primary ?? TerminalShellID(pane: id) }

    /// Every shell of the pane in reading order (a pane that was never split has the one).
    public var shells: [TerminalShellID] { terminalSplit?.tree.leaves ?? [TerminalShellID(pane: id)] }

    /// The shell that has the keyboard when the pane does.
    public var focusedShell: TerminalShellID { terminalSplit?.focused ?? TerminalShellID(pane: id) }

    /// More than one shell.
    public var hasSplitShells: Bool { (terminalSplit?.tree.leafCount ?? 1) > 1 }

    /// The folder `shell` is in: the pane's `path` for the primary one, else the one it last reported (the folder it was split from
    /// until then). `nil` when the pane has no such shell.
    public func folder(ofShell shell: TerminalShellID) -> URL? {
        if shell == primaryShell { return path }
        guard let split = terminalSplit, split.tree.contains(shell) else { return nil }
        return split.folders[shell.raw].map { PathUtil.url($0) } ?? path
    }

    /// A pane rebuilt from the session (a folder that vanished was swapped for its nearest parent) keeps the shells the live pane has: their
    /// ids are the ones the running shells are known by.
    public mutating func keepShells(of live: PaneState) {
        terminalSplit = live.terminalSplit
        programs = live.programs
    }

    /// Split `shell` along `axis`: a new shell, in `folder` (default: the folder `shell` is in), becomes its second half and gets the
    /// keyboard. Returns it; `nil` when this is no terminal or has no such shell.
    @discardableResult
    mutating func splitShell(_ shell: TerminalShellID, along axis: TerminalSplitAxis, in startFolder: URL? = nil) -> TerminalShellID? {
        guard isTerminal, let folder = folder(ofShell: shell) else { return nil }
        var split = terminalSplit ?? TerminalSplit(tree: .leaf(primaryShell), focused: primaryShell, primary: primaryShell)
        let new = TerminalShellID()
        guard let tree = split.tree.splitting(shell, along: axis, new: new) else { return nil }
        split.tree = tree
        split.focused = new
        split.folders[new.raw] = (startFolder?.fileNormalized ?? folder).path
        terminalSplit = split
        return new
    }

    /// Close `shell`: its sibling takes its room, and the keyboard goes to the shell that lay next to it when it had it. The last shell
    /// is not closed here (the pane is: `.pane`'s caller does it). Closing the primary shell makes the first of the others, in reading
    /// order, the primary: the pane's `path` becomes its folder.
    mutating func closeShell(_ shell: TerminalShellID) -> TerminalShellClosed {
        guard isTerminal, shells.contains(shell) else { return .none }
        guard var split = terminalSplit, let closed = split.tree.closing(shell) else { return .pane(TabState.PaneChange()) }
        let wasPrimary = shell == split.primary
        let folderOfClosed = folder(ofShell: shell)
        split.tree = closed.tree
        split.folders.removeValue(forKey: shell.raw)
        if split.focused == shell { split.focused = closed.successor }
        var promoted: TerminalShellID?
        if wasPrimary {
            let next = closed.tree.leaves[0]
            promoted = next
            split.primary = next
            let folder = split.folders.removeValue(forKey: next.raw).map { PathUtil.url($0) } ?? folderOfClosed ?? path
            navigate(to: folder, replace: true)  // a terminal has no history: the pane just says where its primary shell is
        }
        terminalSplit = split.isOneShell(of: id) ? nil : split
        return .shell(promoted: promoted)
    }

    mutating func focusShell(_ shell: TerminalShellID) {
        guard var split = terminalSplit, split.focused != shell, split.tree.contains(shell) else { return }
        split.focused = shell
        terminalSplit = split
    }

    /// The shell went to another folder.
    mutating func setShellFolder(_ shell: TerminalShellID, _ folder: URL) {
        guard isTerminal else { return }
        if shell == primaryShell {
            navigate(to: folder, replace: true)
            return
        }
        guard var split = terminalSplit, split.tree.contains(shell), split.folders[shell.raw] != folder.fileNormalized.path else { return }
        split.folders[shell.raw] = folder.fileNormalized.path
        terminalSplit = split
    }

    /// The divider at `path` set to `share` (the tab keeps the positions, as SP1 does).
    mutating func setSplitShare(at path: TerminalSplitPath, to share: Double) {
        guard var split = terminalSplit, let tree = split.tree.settingShare(at: path, to: share), tree != split.tree else { return }
        split.tree = tree
        terminalSplit = split
    }

    mutating func equalizeShells() {
        guard var split = terminalSplit else { return }
        let tree = split.tree.equalized()
        guard tree != split.tree else { return }
        split.tree = tree
        terminalSplit = split
    }
}

extension PaneState {
    /// What the pane needs so that nothing in it is squeezed (SP1's 240 × 160 pt, more for a terminal that holds many shells): the
    /// tree's minimum (`TerminalSplitTree.minimumSize`: every shell keeps 160 × 80 pt, TM3) and the pane's strip above it. The grid's
    /// dividers and the window's minimum size are made of these.
    public var minimumPaneSize: (width: Double, height: Double) {
        guard isTerminal else { return (SplitMetrics.minPaneWidth, SplitMetrics.minPaneHeight) }
        let shells = (terminalSplit?.tree ?? .leaf(primaryShell)).minimumSize
        return (
            max(SplitMetrics.minPaneWidth, shells.width),
            max(SplitMetrics.minPaneHeight, shells.height + TerminalSplitLimits.paneStripHeight)
        )
    }
}

extension TabState {
    /// The minimum of every pane, for `SplitMetrics`.
    public func paneMinimums() -> [PaneID: (width: Double, height: Double)] {
        Dictionary(uniqueKeysWithValues: panes.map { ($0.id, $0.minimumPaneSize) })
    }

    /// Does some pane need more than SP1's standard minimum (a terminal with many shells)? Then even a single pane makes the window's
    /// minimum size grow.
    public var hasRoomyPanes: Bool {
        panes.contains { $0.minimumPaneSize.width > SplitMetrics.minPaneWidth || $0.minimumPaneSize.height > SplitMetrics.minPaneHeight }
    }

    /// What pane `id` needs at the least (a pane the tab does not have: the standard minimum).
    public func minimumSize(ofPane id: PaneID) -> (width: Double, height: Double) {
        panes.first { $0.id == id }?.minimumPaneSize ?? (SplitMetrics.minPaneWidth, SplitMetrics.minPaneHeight)
    }
}

extension BrowserState {
    /// The shells of a terminal pane, in reading order.
    public func shells(ofPane id: PaneID) -> [TerminalShellID] {
        guard let pane = pane(id), pane.isTerminal else { return [] }
        return pane.shells
    }

    /// "Split Terminal Right / Down": the new shell, which has the keyboard.
    @discardableResult
    public mutating func splitTerminalShell(
        in id: PaneID, shell: TerminalShellID, along axis: TerminalSplitAxis, in folder: URL? = nil
    ) -> TerminalShellID? {
        var made: TerminalShellID?
        mutatePane(id) { made = $0.splitShell(shell, along: axis, in: folder) }
        return made
    }

    /// A shell ended (`exit`) or its split was closed: only that shell goes — the pane closes with its last one (`closeTerminal`).
    public mutating func closeTerminalShell(in id: PaneID, shell: TerminalShellID) -> TerminalShellClosed {
        var outcome = TerminalShellClosed.none
        mutatePane(id) { outcome = $0.closeShell(shell) }
        guard case .pane = outcome else { return outcome }
        guard let change = closeTerminal(id) else { return .none }
        return .pane(change)
    }

    public mutating func focusTerminalShell(in id: PaneID, shell: TerminalShellID) {
        mutatePane(id) { $0.focusShell(shell) }
    }

    public mutating func setTerminalShellFolder(in id: PaneID, shell: TerminalShellID, _ folder: URL) {
        mutatePane(id) { $0.setShellFolder(shell, folder) }
    }

    public mutating func setTerminalSplitShare(in id: PaneID, at path: TerminalSplitPath, to share: Double) {
        mutatePane(id) { $0.setSplitShare(at: path, to: share) }
    }

    public mutating func equalizeTerminalShells(in id: PaneID) {
        mutatePane(id) { $0.equalizeShells() }
    }
}
