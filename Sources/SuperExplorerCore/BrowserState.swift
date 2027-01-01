import Foundation

public struct PaneID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String = UUID().uuidString) { self.raw = raw }
    public var description: String { raw }
}

public struct TabID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String = UUID().uuidString) { self.raw = raw }
    public var description: String { raw }
}

/// One pane: a folder with its own history, selection, view mode, sort and hidden-files flag
/// (shaped like Hap's `PaneState` in `store/browser.ts`). Pure value; the actions are the unit-tested rules of navigation.
public struct PaneState: Sendable, Equatable, Identifiable {
    public let id: PaneID
    public internal(set) var path: URL
    /// Visited folders, oldest first; `historyIndex` points at the current one.
    public internal(set) var history: [URL]
    public internal(set) var historyIndex: Int
    /// What each history entry remembers from when it was left (its selection and scroll position, N1): always the same
    /// length as `history`. Back / Forward bring the folder back as it was left.
    public internal(set) var historyMemory: [HistoryMemory]
    /// Selected entries, in the order they were added.
    public var selection: [URL]
    /// The entry a ⇧-click range starts from.
    public var anchor: URL?
    /// The id of a registered view (`"list"`, `"icon"`, `"column"`…).
    public var viewMode: String
    public var sort: SortSpec
    public var showHidden: Bool
    /// A terminal pane's file pane, the one it was opened from: the two follow each other (TM2, `TabState.followTarget`).
    public var partner: PaneID?
    /// The pane is searching (S1): non-nil while the search field has text. The pane shows the results instead of its folder,
    /// and anything that takes the folder's place while a search runs (the launcher bar, LB1) reads `isSearching`.
    /// Navigating anywhere ends it; Back closes it first (Hap's Q2.9).
    public var search: SearchSpec?
    /// The pane lists every file tagged with this Finder tag instead of its folder (T1, Hap's "Files tagged Red"); `nil` = its folder.
    /// Navigating anywhere ends it, Back closes it first and stays in the folder (Hap's Q2.9), and it is never restored with a session.
    public internal(set) var taggedFiles: String?
    /// A terminal pane that has been split (TM3): the shells it holds. `nil` = one shell, the pane's own (`TerminalShells.swift`).
    public internal(set) var terminalSplit: TerminalSplit?
    /// What the shells of a pane that came back are to start again (TM12), by shell; read once, when a shell starts.
    public internal(set) var programs: [String: ShellProgram] = [:]

    public init(
        id: PaneID = PaneID(), path: URL, viewMode: String = "list", sort: SortSpec = .default,
        showHidden: Bool = false
    ) {
        let p = path.fileNormalized
        self.id = id
        self.path = p
        self.history = [p]
        self.historyIndex = 0
        self.historyMemory = [HistoryMemory()]
        self.selection = []
        self.anchor = nil
        self.viewMode = viewMode
        self.sort = sort
        self.showHidden = showHidden
        self.search = nil
        self.taggedFiles = nil
        self.terminalSplit = nil
    }

    /// A search is open in this pane (S1).
    public var isSearching: Bool { search != nil }

    /// An overlay takes the folder's place: a search's results (S1) or the files of a Finder tag (T1). At most one is open — opening
    /// one ends the other. **Back closes it first**, and the pane stays in its folder; only then does Back go on in the history (Q2.9).
    public var hasOverlay: Bool { search != nil || taggedFiles != nil }

    public var canGoBack: Bool { historyIndex > 0 || hasOverlay }
    public var canGoForward: Bool { historyIndex < history.count - 1 }
    public var canGoUp: Bool { !path.isFilesystemRoot }

    /// Go to `url`. Navigating to the folder we are already in adds no history (but still applies `select`).
    /// `replace` rewrites the current history entry instead of adding one (a folder that moved, a redirect). A new entry
    /// drops what lay ahead of it, and the oldest ones past `historyLimit`.
    public mutating func navigate(to url: URL, select: [URL] = [], replace: Bool = false) {
        closeOverlay()  // going anywhere (even to the folder we are in) ends a search or a tag's list
        let target = url.fileNormalized
        if target != path {
            if replace {
                history[historyIndex] = target
                historyMemory[historyIndex] = HistoryMemory()  // another folder now: nothing it remembered applies
            } else {
                rememberLeaving()
                history.removeSubrange((historyIndex + 1)...)
                historyMemory.removeSubrange((historyIndex + 1)...)
                history.append(target)
                historyMemory.append(HistoryMemory())
                if history.count > Self.historyLimit {
                    let extra = history.count - Self.historyLimit
                    history.removeFirst(extra)
                    historyMemory.removeFirst(extra)
                }
                historyIndex = history.count - 1
            }
            path = target
        }
        selection = select.map(\.fileNormalized)
        anchor = selection.last
    }

    /// End whatever overlay is open (a search, a tag's list) — the ONE rule for leaving one, used by Back, `navigate` and Forward.
    /// What was selected in it all over the disk is not the folder's selection: only the items directly in the folder stay
    /// selected (Hap's Q2.9 — the folder you were looking at comes back as you left it; anything that remembers the selection from
    /// here on, the history (N1), keeps only those). Nothing open = nothing changes.
    private mutating func closeOverlay() {
        guard hasOverlay else { return }
        search = nil
        taggedFiles = nil
        selection = selection.filter { $0.parentFolder == path }
        if let a = anchor, !selection.contains(a) { anchor = selection.last }
    }

    /// Back. While a search or a tag's list is open it closes that and stays in the folder (Q2.9); the next Back goes on in the
    /// history.
    @discardableResult
    public mutating func goBack() -> Bool {
        guard canGoBack else { return false }
        if hasOverlay {
            closeOverlay()
            return true
        }
        return go(to: historyIndex - 1)
    }

    @discardableResult
    public mutating func goForward() -> Bool { go(to: historyIndex + 1) }

    /// Jump to another entry of the history (Forward, and the Back / Forward buttons' menus). The selection comes back as it was
    /// left. An open search or tag's list ends first, as any navigation ends it (`closeOverlay`): what the entry being left remembers
    /// is only the selected items directly in its folder, never hits from all over the tree.
    @discardableResult
    public mutating func go(to index: Int) -> Bool {
        guard history.indices.contains(index), index != historyIndex else { return false }
        closeOverlay()
        rememberLeaving()
        historyIndex = index
        path = history[index]
        selection = historyMemory[index].selection
        anchor = historyMemory[index].anchor
        return true
    }

    /// Save the selection of the entry we are about to leave (its scroll position is saved by the view: `recordScroll`).
    private mutating func rememberLeaving() {
        historyMemory[historyIndex].selection = selection
        historyMemory[historyIndex].anchor = anchor
    }

    /// The scroll position the view reports for the entry being left, or for this one when another view takes its place (`nil` = at the top /
    /// nothing to remember). It belongs to what is selected now.
    public mutating func recordScroll(_ scroll: ScrollState?) {
        historyMemory[historyIndex].scroll = scroll
        rememberLeaving()
    }

    /// Where this entry was scrolled when it was left; `nil` for a fresh folder. Only as long as the same items are selected: the memory of an
    /// entry Back once brought stays, and a view that was made anew there later (after a search, another view) went to the place of that
    /// time instead of what the user had selected since (X28).
    public var rememberedScroll: ScrollState? {
        let memory = historyMemory[historyIndex]
        return memory.selection == selection ? memory.scroll : nil
    }

    /// List the files tagged `name` in this pane: what was selected is not on screen any more. `nil` = back to the folder (Escape,
    /// the banner's ✕) — by the same rule as Back (`closeOverlay`): the selected files that are in the folder stay selected.
    public mutating func setTaggedFiles(_ name: String?) {
        guard taggedFiles != name else { return }
        guard let name else { return closeOverlay() }
        search = nil  // one overlay at a time
        taggedFiles = name
        selection = []
        anchor = nil
    }

    /// Up one folder, leaving the folder we came from selected.
    @discardableResult
    public mutating func goUp() -> Bool {
        guard canGoUp else { return false }
        let from = path
        navigate(to: from.parentFolder, select: [from])
        return true
    }
}

/// How a tab arranges its panes (SP1; the rules are in `SplitLayout.swift`): one pane, two side by side, two stacked, or four
/// in a grid (a grid with three panes lays them out as two on top and one spanning the bottom).
public enum TabLayout: String, Sendable, Codable, CaseIterable {
    case single, right, down, quad
}

public struct TabState: Sendable, Equatable, Identifiable {
    public let id: TabID
    public var panes: [PaneState]
    public var activePaneID: PaneID
    public var layout: TabLayout
    /// Where the dividers of a split tab sit (SP1): the shares of the first column and the first row. Kept per tab and saved with the session.
    public var split: SplitSizes
    /// The saved terminal setup (TM5) this tab was saved as or opened from; `nil` = none. Kept with the session. A setup that has since
    /// been removed leaves a stale id here — ask `TerminalSetups`, never assume the id names a setup that exists.
    public var setupID: String?

    public init(
        id: TabID = TabID(), panes: [PaneState], activePaneID: PaneID? = nil, layout: TabLayout = .single, split: SplitSizes = .equal,
        setupID: String? = nil
    ) {
        precondition(!panes.isEmpty, "a tab has at least one pane")
        self.id = id
        self.panes = panes
        self.activePaneID = activePaneID ?? panes[0].id
        self.layout = layout
        self.split = split
        self.setupID = setupID
    }

    public var activePane: PaneState {
        panes.first { $0.id == activePaneID } ?? panes[0]
    }
}

/// The whole of one window's browsing state: tabs → panes. The `@Observable` `BrowserModel` in the app wraps this value
/// and forwards every action, so the rules live here, pure and unit-tested.
public struct BrowserState: Sendable, Equatable {
    public private(set) var tabs: [TabState]
    public private(set) var activeTabID: TabID

    public init(startPath: URL, viewMode: String = "list") {
        let pane = PaneState(path: startPath, viewMode: viewMode)
        let tab = TabState(panes: [pane])
        self.tabs = [tab]
        self.activeTabID = tab.id
    }

    /// A state that holds exactly this tab (a restored session: one native tab = one window controller = one tab here).
    public init(tab: TabState) {
        self.tabs = [tab]
        self.activeTabID = tab.id
    }

    // MARK: lookup

    public var activeTab: TabState { tabs.first { $0.id == activeTabID } ?? tabs[0] }
    public var activePane: PaneState { activeTab.activePane }

    public func pane(_ id: PaneID) -> PaneState? {
        for tab in tabs { if let p = tab.panes.first(where: { $0.id == id }) { return p } }
        return nil
    }

    public func tab(containing id: PaneID) -> TabState? {
        tabs.first { $0.panes.contains { $0.id == id } }
    }

    // MARK: tabs

    @discardableResult
    public mutating func openTab(at url: URL, activate: Bool = true) -> TabID {
        let src = activePane
        let mode = src.listsFolder ? src.viewMode : activeTab.filePanes.first?.viewMode ?? "list"
        let pane = PaneState(path: url, viewMode: mode, sort: src.sort, showHidden: src.showHidden)
        let tab = TabState(panes: [pane])
        tabs.append(tab)
        if activate { activeTabID = tab.id }
        return tab.id
    }

    /// The last tab is never closed.
    public mutating func closeTab(_ id: TabID) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if activeTabID == id { activeTabID = tabs[min(i, tabs.count - 1)].id }
    }

    public mutating func activateTab(_ id: TabID) {
        if tabs.contains(where: { $0.id == id }) { activeTabID = id }
    }

    public mutating func activatePane(_ id: PaneID) {
        guard let ti = tabs.firstIndex(where: { $0.panes.contains { $0.id == id } }) else { return }
        tabs[ti].activePaneID = id
        activeTabID = tabs[ti].id
    }

    // MARK: pane actions

    /// Run `body` on the tab with this id (the split rules of `SplitLayout.swift` change a tab as a whole). Returns whether it exists.
    @discardableResult
    public mutating func mutateTab(_ id: TabID, _ body: (inout TabState) -> Void) -> Bool {
        guard let ti = tabs.firstIndex(where: { $0.id == id }) else { return false }
        body(&tabs[ti])
        return true
    }

    /// Run `body` on the pane with this id. Returns whether it exists.
    @discardableResult
    public mutating func mutatePane(_ id: PaneID, _ body: (inout PaneState) -> Void) -> Bool {
        for ti in tabs.indices {
            if let pi = tabs[ti].panes.firstIndex(where: { $0.id == id }) {
                body(&tabs[ti].panes[pi])
                return true
            }
        }
        return false
    }

    public mutating func navigate(_ id: PaneID, to url: URL, select: [URL] = [], replace: Bool = false) {
        mutatePane(id) { $0.navigate(to: url, select: select, replace: replace) }
    }

    @discardableResult public mutating func goBack(_ id: PaneID) -> Bool {
        var changed = false
        mutatePane(id) { changed = $0.goBack() }
        return changed
    }

    @discardableResult public mutating func goForward(_ id: PaneID) -> Bool {
        var changed = false
        mutatePane(id) { changed = $0.goForward() }
        return changed
    }

    @discardableResult public mutating func goUp(_ id: PaneID) -> Bool {
        var changed = false
        mutatePane(id) { changed = $0.goUp() }
        return changed
    }

    /// `normalized: true` says the URLs already went through `fileNormalized` (they came from a listing): the 100,000 URLs of a
    /// ⌘A are then stored as they are instead of being rebuilt one by one (~0.4 s).
    public mutating func setSelection(_ id: PaneID, _ urls: [URL], anchor: URL? = nil, normalized: Bool = false) {
        mutatePane(id) {
            $0.selection = normalized ? urls : urls.map(\.fileNormalized)
            $0.anchor = (normalized ? anchor : anchor?.fileNormalized) ?? $0.selection.last
        }
    }

    public mutating func setViewMode(_ id: PaneID, _ mode: String) { mutatePane(id) { $0.viewMode = mode } }
    public mutating func setSort(_ id: PaneID, _ sort: SortSpec) { mutatePane(id) { $0.sort = sort } }
    public mutating func setShowHidden(_ id: PaneID, _ on: Bool) { mutatePane(id) { $0.showHidden = on } }

    /// Open, change or (`nil`) close the pane's search. A blank text closes it.
    public mutating func setSearch(_ id: PaneID, _ spec: SearchSpec?) {
        mutatePane(id) {
            $0.search = (spec?.isBlank ?? true) ? nil : spec
            if $0.search != nil { $0.taggedFiles = nil }  // one overlay at a time: a search takes a tag's list's place
        }
    }

    public mutating func setTaggedFiles(_ id: PaneID, _ name: String?) { mutatePane(id) { $0.setTaggedFiles(name) } }
}
