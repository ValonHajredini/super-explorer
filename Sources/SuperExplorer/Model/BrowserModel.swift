import Foundation
import Observation
import SuperExplorerCore

/// One window's browsing state: tabs → panes → `{ path, history, selection, viewMode, sort, showHidden }`
/// (Hap's `store/browser.ts`). A thin `@Observable` wrapper over the pure `BrowserState` (SuperExplorerCore) where the
/// navigation rules live and are unit-tested. SwiftUI reads it directly; AppKit views follow it with `ObservationLoop`.
@Observable
final class BrowserModel {
    private(set) var state: BrowserState

    @ObservationIgnored private var entriesByPane: [PaneID: PaneEntries] = [:]
    /// Where each pane's view says it is scrolled right now (`ScrollStateful`): asked for the moment a pane LEAVES a
    /// folder, so Back / Forward bring it back at the same place (N1). Registered by `PaneViewController`.
    @ObservationIgnored var scrollSavers: [PaneID: @MainActor () -> ScrollState?] = [:]
    /// Goes up whenever the user goes somewhere in the pane they are in (a folder, a tag, Back, Up) or chooses another view for it. What they were
    /// typing in the search field or the address bar is over then, and the files get the keyboard (`PaneAreaViewController`). A folder that was
    /// renamed or went away under the pane, or a terminal's `cd` beside it, does not count: they take nothing from who is typing.
    private(set) var journeys = 0
    /// Called before the user goes somewhere or chooses another view: a file's name that is still being typed in a pane is kept first, as a
    /// click elsewhere keeps it. Left to the reload that follows, it was thrown away, and in the gallery its field stayed open over the next
    /// folder (X28). `PaneAreaViewController` sets it.
    @ObservationIgnored var onDeparture: (@MainActor () -> Void)?
    /// Run just before a pane goes to another folder without being asked (the terminal beside it did a `cd`).
    @ObservationIgnored var onTakenElsewhere: (@MainActor (PaneID) -> Void)?
    /// How often the user has selected something else in each pane: a click, an arrow key, a typed name. (What the app itself selects or lets
    /// go of does not count.) What an operation brings is not selected over their head: `Arrivals`.
    @ObservationIgnored private var picksByPane: [PaneID: Int] = [:]

    init(startPath: URL) {
        state = BrowserState(startPath: startPath)
        for tab in state.tabs { for pane in tab.panes { _ = paneEntries(pane.id) } }
    }

    /// A model that starts from a state built elsewhere: a restored session tab, or a new tab that copies how the one it
    /// was opened from looks (`Features/Windows`). A native window tab is one window controller with one model, so the
    /// state holds exactly one `TabState` (its panes); the model's own `openTab` is not used by the shell.
    init(state: BrowserState) {
        self.state = state
        for tab in state.tabs { for pane in tab.panes { _ = paneEntries(pane.id) } }
    }

    // MARK: reading

    var activeTab: TabState { state.activeTab }
    var activePane: PaneState { state.activePane }
    func pane(_ id: PaneID) -> PaneState? { state.pane(id) }

    @ObservationIgnored private var selectedCache: [PaneID: (version: Int, selection: [URL], result: [FileEntry])] = [:]

    /// The entries the pane's views show (created and bound on first use).
    func paneEntries(_ id: PaneID) -> PaneEntries {
        if let existing = entriesByPane[id] { return existing }
        let entries = PaneEntries(paneID: id, model: self)
        // a pane that was closed (SP1) may still be asked by a view of its that is being taken down: an empty answer, never kept
        guard let pane = state.pane(id) else { return entries }
        entriesByPane[id] = entries
        entries.bind(pane)
        return entries
    }

    /// How long the pane's folder took to list the last time, in ms (the test driver reports it).
    func listingMilliseconds(_ id: PaneID) -> Double {
        guard let pane = state.pane(id) else { return 0 }
        return AppServices.shared.directories.listing(for: pane.path).lastListMilliseconds
    }

    /// The entries the selection names that the pane currently shows, in display order.
    func selectedEntries(_ id: PaneID) -> [FileEntry] {
        guard let pane = state.pane(id) else { return [] }
        let shown = paneEntries(id)
        // Menu validation and every command's `when` ask this on each key press: with 100,000 rows selected, hashing the selection and
        // the listing each time costs ~0.3 s. The answer only changes with the selection or the entries (an array compares in O(1)
        // while both sides share one buffer, which is the usual case).
        // `entries` is read FIRST, on every call, cache hit or not: an observer of the selection (Quick Look's panel, a SwiftUI view)
        // must be told when the selected entries change on disk too — `entriesVersion` is not observed, so a hit that skipped this
        // read would leave such an observer following the selection only (a file saved under the panel was never drawn again).
        let entries = shown.entries
        if let cached = selectedCache[id], cached.version == shown.entriesVersion, cached.selection == pane.selection { return cached.result }
        let result: [FileEntry]
        if pane.selection.isEmpty {
            result = []
        } else if RowSelection.isWholeList(pane.selection, of: entries) {
            result = entries  // ⌘A: everything, no hashing
        } else {
            // one lookup per selected item (an arrow key in a 100,000-row folder used to hash every row's URL: ~50 ms a key)
            let rows = shown.index.rows(of: pane.selection)
            result = rows.count == entries.count ? entries : rows.map { entries[$0] }
        }
        selectedCache[id] = (shown.entriesVersion, pane.selection, result)
        return result
    }

    // MARK: actions

    /// `byUser: false` = nobody asked for it here (the terminal beside this pane went to another folder).
    func navigate(_ id: PaneID, to url: URL, select: [URL] = [], replace: Bool = false, byUser: Bool = true) {
        // `replace` moves what the pane already shows (a vanished folder, an ejected drive): a terminal only takes the new name
        if byUser, !replace { onDeparture?() }
        guard let id = replace ? id : filePane(for: id, at: url) else { return }
        if !byUser, !replace, state.pane(id)?.path != url.fileNormalized { onTakenElsewhere?(id) }
        if !replace { rememberScroll(id) }
        state.navigate(id, to: url, select: select, replace: replace)
        if replace || !byUser { sync(id) } else { arrived(id) }
    }

    func goBack(_ id: PaneID) { walk(filePane(for: id)) { $0.goBack($1) } }
    func goForward(_ id: PaneID) { walk(filePane(for: id)) { $0.goForward($1) } }
    func goUp(_ id: PaneID) { walk(filePane(for: id)) { $0.goUp($1) } }
    /// Walk to an entry of the pane's history (a Back / Forward button's menu).
    func go(_ id: PaneID, toHistory index: Int) { walk(id) { $0.go($1, toHistory: index) } }

    private func walk(_ id: PaneID?, _ step: (inout BrowserState, PaneID) -> Bool) {
        guard let id else { return }
        onDeparture?()
        rememberScroll(id)
        if step(&state, id) { arrived(id) }
    }

    private func arrived(_ id: PaneID) {
        if id == state.activePane.id { journeys += 1 }
        sync(id)
    }

    // MARK: terminals (TM1: `Features/Terminal`; the rules are Core's `TerminalPane`)

    /// "Open Terminal Here": the terminal for `folder`, made active (`BrowserState.openTerminal`, TM4: no file pane is ever replaced).
    /// `.shell` = the tab is full and the nearest terminal pane (now active) should get a new shell: the caller makes that split, as
    /// it knows how much room the shell has.
    @discardableResult
    func openTerminal(in folder: URL, from origin: PaneID) -> TerminalPlacement? {
        arrive(state.openTerminal(in: folder, from: origin))
    }

    /// "Open Terminal in New Pane" (TM2, TM4): another terminal for `folder`, made active.
    @discardableResult
    func openNewTerminal(in folder: URL, from origin: PaneID) -> TerminalPlacement? {
        arrive(state.openNewTerminal(in: folder, from: origin))
    }

    private func arrive(_ placed: TerminalPlacement?) -> TerminalPlacement? {
        guard let placed, placed.outcome != .noRoom else { return placed }
        release(placed.change)
        sync(placed.id)
        return placed
    }

    /// The file pane beside `id` (itself when it lists files), made active; made when the tab has only terminals.
    @discardableResult
    func revealFilePane(near id: PaneID) -> PaneID? { filePane(for: id) }

    /// A terminal pane goes away (or, alone in its tab, turns back into a list).
    func closeTerminal(_ id: PaneID) {
        guard let change = state.closeTerminal(id) else { return }
        release(change)
        sync(id)
    }

    /// The terminal's shell went to another folder.
    func setTerminalFolder(_ id: PaneID, _ folder: URL) {
        state.setTerminalFolder(id, folder)
        sync(id)
    }

    // MARK: the shells of a split terminal (TM3: `Features/Terminal`; the rules are Core's `TerminalSplitTree` / `TerminalShells`)

    /// Split `shell` of terminal pane `id` along `axis`: the new shell (in the same folder) has the keyboard.
    @discardableResult
    func splitTerminalShell(in id: PaneID, shell: TerminalShellID, along axis: TerminalSplitAxis, in folder: URL? = nil) -> TerminalShellID? {
        state.splitTerminalShell(in: id, shell: shell, along: axis, in: folder)
    }

    /// One shell of a terminal pane ended or its split was closed: only it goes, its sibling takes its room; the pane's last shell
    /// closes the pane as `closeTerminal` does. When the primary shell went, the pane's folder is the new primary's.
    @discardableResult
    func closeTerminalShell(in id: PaneID, shell: TerminalShellID) -> TerminalShellClosed {
        let outcome = state.closeTerminalShell(in: id, shell: shell)
        switch outcome {
        case .pane(let change):
            release(change)
            sync(id)
        case .shell(let promoted):
            if promoted != nil { sync(id) }
        case .none:
            break
        }
        return outcome
    }

    func focusTerminalShell(in id: PaneID, shell: TerminalShellID) {
        guard let pane = state.pane(id), pane.hasSplitShells, pane.focusedShell != shell else { return }
        state.focusTerminalShell(in: id, shell: shell)
    }

    /// A shell other than the primary one went to another folder (the primary's is the pane's, `setTerminalFolder`).
    func setTerminalShellFolder(in id: PaneID, shell: TerminalShellID, _ folder: URL) {
        guard let pane = state.pane(id), pane.folder(ofShell: shell)?.realPath != folder.realPath || shell == pane.primaryShell else { return }
        state.setTerminalShellFolder(in: id, shell: shell, folder)
        if shell == pane.primaryShell { sync(id) }
    }

    /// A divider of the pane's shells was dragged, double-clicked or moved by a key: the new share, kept with the tab and the session.
    func setTerminalSplitShare(in id: PaneID, at path: TerminalSplitPath, to share: Double) {
        guard let pane = state.pane(id), let split = pane.terminalSplit, split.tree.share(at: path) != TerminalSplitTree.sane(share) else { return }
        state.setTerminalSplitShare(in: id, at: path, to: share)
    }

    func equalizeTerminalShells(in id: PaneID) { state.equalizeTerminalShells(in: id) }

    /// The pane that answers when `id` is asked to show files: `id`, or — a terminal shows none — the file pane beside it.
    private func filePane(for id: PaneID, at folder: URL? = nil) -> PaneID? {
        guard let pane = state.pane(id) else { return nil }
        guard !pane.listsFolder else { return id }
        // NB1: the Super Drop map alone in its tab turns into the folder's list (Finder's AirDrop window goes to the folder it is asked
        // for); beside a file pane it leaves that one to answer
        if pane.isSuperDrop, state.tab(containing: id)?.filePane(near: id) == nil {
            state.leaveSuperDrop(id)
            sync(id)
            return id
        }
        guard let found = state.revealFilePane(near: id, at: folder) else { return nil }
        release(found.change)
        return found.id
    }

    /// The pane shows the Super Drop map instead of a folder (NB1). Not `setViewMode`: that one asks a pane that lists no folder to hand the
    /// request to a file pane beside it.
    func showSuperDrop(in id: PaneID) {
        guard state.pane(id) != nil else { return }
        state.setViewMode(id, PaneViewMode.superDrop)
        sync(id)
    }

    /// `normalized: true` = the URLs come from a listing (already normal), so a 100,000-row ⌘A neither rebuilds nor re-compares them.
    /// `byUser: false` = nobody picked this (`picks`): a copy has arrived, a file is gone from the disk.
    func setSelection(_ id: PaneID, _ urls: [URL], anchor: URL? = nil, normalized: Bool = false, byUser: Bool = true) {
        guard let current = state.pane(id) else { return }
        let wanted = normalized ? urls : urls.map(\.fileNormalized)
        // an unchanged selection (the same array, usually: equal arrays sharing one buffer compare in O(1)) changes nothing — unless
        // the caller names another anchor
        if current.selection == wanted, anchor == nil || anchor?.fileNormalized == current.anchor { return }
        if byUser { picksByPane[id, default: 0] += 1 }
        state.setSelection(id, wanted, anchor: anchor, normalized: true)
    }

    func picks(in id: PaneID) -> Int { picksByPane[id] ?? 0 }

    /// `remembered`: the folder the pane came to has a view of its own (`FolderViewMemoryFeature`); else the user chose it.
    func setViewMode(_ id: PaneID, _ mode: String, remembered: Bool = false) {
        guard let id = filePane(for: id) else { return }
        let changes = state.pane(id)?.viewMode != mode
        if changes, !remembered { onDeparture?() }
        state.setViewMode(id, mode)
        if changes, !remembered { arrived(id) } else { sync(id) }
    }
    func setSort(_ id: PaneID, _ sort: SortSpec) { guard let id = filePane(for: id) else { return }; state.setSort(id, sort); sync(id) }
    func setShowHidden(_ id: PaneID, _ on: Bool) { guard let id = filePane(for: id) else { return }; state.setShowHidden(id, on); sync(id) }
    /// List the files tagged `name` in the pane (T1); `nil` = the folder again. The entries come from `PaneEntrySources`.
    func setTaggedFiles(_ id: PaneID, _ name: String?) {
        guard let id = name == nil ? id : filePane(for: id) else { return }
        onDeparture?()
        state.setTaggedFiles(id, name)
        if name == nil { sync(id) } else { arrived(id) }  // a tag in the sidebar is a place to go to, like a folder there
    }

    /// Open, change or (`nil`, or blank text) close the pane's search (S1). `Features/Search` follows it and shows the results.
    func setSearch(_ id: PaneID, _ spec: SearchSpec?) {
        guard let id = (spec?.isBlank ?? true) ? id : filePane(for: id) else { return }
        guard state.pane(id)?.search != ((spec?.isBlank ?? true) ? nil : spec) else { return }
        state.setSearch(id, spec)
    }

    func openTab(at url: URL, activate: Bool = true) {
        state.openTab(at: url, activate: activate)
        for pane in state.tabs.flatMap(\.panes) { _ = paneEntries(pane.id) }
    }

    /// (The pane that is the active one already changes nothing: a write to `state`, even an equal one, makes everything that follows the
    /// window look again.)
    func activatePane(_ id: PaneID) {
        guard state.activeTab.activePaneID != id else { return }
        state.activatePane(id)
    }

    // MARK: split panes (SP1: `Features/SplitView`; the rules are Core's `SplitLayout`)

    /// Show the tab as one, two or four panes. A new pane copies the active pane; fewer panes keep the active one.
    func setLayout(_ layout: TabLayout) { release(state.setLayout(layout)) }

    /// Close a pane (never the last one); the pane before it becomes the active one when it was.
    func closePane(_ id: PaneID) {
        guard let change = state.closePane(id) else { return }
        release(change)
    }

    /// Where the tab's dividers sit (the share of the first column / row). The panes' views follow.
    func setSplitSizes(_ sizes: SplitSizes) {
        guard sizes != state.activeTab.split else { return }
        state.setSplitSizes(sizes)
    }

    /// Panes that came get their listing; panes that went let go of theirs (and of their scroll memory).
    private func release(_ change: TabState.PaneChange) {
        for id in change.added { _ = paneEntries(id) }
        for id in change.removed {
            entriesByPane.removeValue(forKey: id)?.unbind()
            scrollSavers[id] = nil
            selectedCache[id] = nil
            picksByPane[id] = nil
        }
    }

    // MARK: saved terminal setups (TM5: `Features/TerminalSetups`; the rules are Core's `TerminalSetups`)

    /// This tab is (`nil`: no longer is) the saved setup `id`.
    func setSetupID(_ id: String?) {
        guard state.activeTab.setupID != id else { return }
        state.setSetupID(id)
    }

    /// "Open Here": this tab turns into `setup` — its file panes navigate to the setup's folders (keeping their history), its terminals
    /// are the setup's, new. The caller has asked about busy shells first (`TerminalCloseGuard`); the shells of the panes that go end when
    /// the terminal host sees them gone. `nil` when the setup holds nothing to open.
    @discardableResult
    func becomeSetup(_ setup: TerminalSetup) -> TabState? {
        guard let next = state.activeTab.becoming(setup) else { return nil }
        let change = state.replaceActiveTab(with: next)
        release(change)
        for pane in next.panes { sync(pane.id) }  // a file pane that stayed shows its new folder, view and sort
        return next
    }

    /// A restored pane whose folder (or history) turned out to be gone: swap in the sanitized one — unless the user has
    /// already gone somewhere else in the few milliseconds the check took. The selection they may have made stays.
    func applyRestoredPane(_ id: PaneID, from original: SessionPane, sanitized: SessionPane) {
        guard let pane = state.pane(id), pane.path == PathUtil.url(original.path), sanitized != original else { return }
        var restored = PaneState(restoring: sanitized, id: id)
        restored.partner = pane.partner
        restored.keepShells(of: pane)
        if restored.path == pane.path {
            restored.selection = pane.selection
            restored.anchor = pane.anchor
        }
        state.mutatePane(id) { $0 = restored }
        sync(id)
    }

    /// Drop selected paths that no longer exist (a fresh listing says so) — never while only the *filtered* view lacks them
    /// (a hidden file stays selected if it still exists).
    func pruneSelection(_ id: PaneID, keeping shown: Set<URL>, allListed: Set<URL>) {
        guard let pane = state.pane(id) else { return }
        let kept = pane.selection.filter { allListed.contains($0) && shown.contains($0) }
        if kept != pane.selection { state.setSelection(id, kept) }
    }

    /// Ask the pane's view where it is scrolled, before the pane leaves the folder (what Back brings back). Not while it searches:
    /// the view on screen is then the results (S1), not the folder — the entry keeps where its folder was last left.
    private func rememberScroll(_ id: PaneID) {
        guard let saver = scrollSavers[id], state.pane(id)?.isSearching != true else { return }
        state.recordScroll(id, saver())
    }

    /// The pane stays in its folder, but its view makes room for another one: the view `viewMode` the user chose, or (`nil`) the results of a
    /// search. The entry keeps where it stands, so the view comes back as it was (X28) — unless it already knows where `viewMode` was: Back has
    /// just brought the folder, and the view the folder was left in comes a moment later.
    func viewMakesRoom(_ id: PaneID, for viewMode: String?) {
        guard let saver = scrollSavers[id], let pane = state.pane(id) else { return }
        if let viewMode, pane.rememberedScroll?.viewMode == viewMode { return }
        state.recordScroll(id, saver())
    }

    // MARK: follow moves (U1 — see `FollowMoves`)

    /// A folder was renamed or moved: every pane of this window that shows it, or holds it in its history or selection, follows — and stays
    /// where it is scrolled (X28).
    func followMoves(_ moves: [PathMove]) {
        let table = PathMoveTable(moves)
        for pane in state.tabs.flatMap(\.panes) where table.destination(of: pane.path.path) != nil { staysWhereItIs(pane.id) }
        follow { $0.followMoves(table) }
    }

    /// Changes `state` only when a pane of this window is concerned: every rename made all the tabs look at everything they show again.
    private func follow(_ change: (inout BrowserState) -> [PaneID]) {
        var next = state
        let changed = change(&next)
        guard !changed.isEmpty else { return }
        state = next
        for id in changed { sync(id) }
    }

    /// The files leave the screen, or the folder gets another name, and nobody went anywhere: the entry keeps where the view stands. (A view
    /// that shows no files at this moment — the "no longer exists" of a folder that is about to be followed — has nothing to say about it.)
    func staysWhereItIs(_ id: PaneID) {
        guard state.pane(id)?.isSearching != true, let place = scrollSavers[id]?() else { return }
        state.recordScroll(id, place)
    }

    /// Items went to the Trash: a pane inside one goes to the folder above it, and nobody keeps a trashed item selected.
    func followTrashed(_ trashed: [URL]) {
        follow { $0.followTrashed(trashed) }
    }

    private func sync(_ id: PaneID) {
        guard let pane = state.pane(id) else { return }
        paneEntries(id).bind(pane)
    }
}
