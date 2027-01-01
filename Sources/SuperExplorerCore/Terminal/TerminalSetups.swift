import Foundation

// Saved terminal setups (TM5): a tab's arrangement — its layout and divider shares, each file pane's folder, view, sort and hidden flag,
// each terminal pane with its split shells (TM3), their shares and folders — kept under a name, shown as chips in every window's status
// bar, and brought back with a click. Besides layout and folders it knows the dev servers and agents its shells ran (TM12, `ShellProgram`);
// no other command is ever kept or run.
//
// The tab's snapshot is Session.swift's own encoding (`SessionTab`), so there is no second format; what a setup leaves out of it is
// what is about THIS moment (history, selection, the setup id itself). Pure value rules, unit-tested in `TerminalSetupsTests`.

/// One saved setup.
public struct TerminalSetup: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The arrangement, as `TabState.setupSnapshot` made it.
    public var tab: SessionTab

    public init(id: String = UUID().uuidString, name: String, tab: SessionTab) {
        self.id = id
        self.name = name
        self.tab = tab
    }
}

/// Every saved setup, in the order the chips show them (the order they were saved in). The file is `<settings>/terminal-setups.json`.
public struct TerminalSetups: Codable, Equatable, Sendable {
    public static let namespace = "terminal-setups"
    public static let currentVersion = 1
    /// A damaged or hand-edited file must not fill the footer: the first ones are kept.
    public static let maxItems = 100
    public static let maxNameLength = 60

    public var version: Int
    public var items: [TerminalSetup]

    public init(items: [TerminalSetup] = [], version: Int = TerminalSetups.currentVersion) {
        self.version = version
        self.items = items
    }

    private enum CodingKeys: String, CodingKey { case version, items }

    /// A file of another version, or one that is not this shape, reads as no setups. One damaged setup among good ones is skipped, the
    /// others stay: it is the user's work, and a single bad entry must not cost them all of it.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Self.currentVersion
        guard version == Self.currentVersion else {
            self.init(items: [], version: version)
            return
        }
        var items: [TerminalSetup] = []
        if var list = try? c.nestedUnkeyedContainer(forKey: .items) {
            // the first `maxItems` good ones are kept, so a hostile list of a million entries is not decoded (nor compared) to the end
            while !list.isAtEnd, items.count < Self.maxItems {
                if let item = try? list.decode(TerminalSetup.self) {
                    if Self.isUsable(item), !items.contains(where: { $0.id == item.id }) { items.append(item) }
                } else {
                    _ = try? list.decode(Skip.self)  // step over the damaged entry
                }
            }
        }
        self.init(items: Array(items.prefix(Self.maxItems)), version: version)
    }

    private struct Skip: Decodable {}

    /// A setup that can be brought back: it has a name and at least one pane.
    static func isUsable(_ setup: TerminalSetup) -> Bool {
        !setup.id.isEmpty && !setup.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !setup.tab.panes.isEmpty
    }

    /// The text a file holds → the setups; anything unreadable → none.
    public static func read(_ data: Data?) -> TerminalSetups {
        guard let data, let setups = try? JSONDecoder().decode(TerminalSetups.self, from: data) else { return TerminalSetups() }
        return setups
    }

    // MARK: asking

    public func setup(id: String?) -> TerminalSetup? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    public func contains(id: String?) -> Bool { setup(id: id) != nil }

    /// The id, when it names a setup that exists: a tab can hold the id of one that was removed since.
    public func live(_ id: String?) -> String? { contains(id: id) ? id : nil }

    // MARK: names

    /// A name as it is kept: lines and runs of spaces folded, ends trimmed, at most `maxNameLength` characters. `nil` = nothing left.
    public static func cleaned(_ name: String) -> String? {
        let folded = name.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !folded.isEmpty else { return nil }
        return folded.count > maxNameLength ? String(folded.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces) : folded
    }

    /// The name the Save sheet starts with: the folder's name, and "mybenpapi 2" when a setup of that name exists (several setups of
    /// one project are common; two chips of one name tell nothing apart).
    public func suggestedName(for folderName: String) -> String {
        let base = Self.cleaned(folderName) ?? "Setup"
        let taken = Set(items.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    // MARK: changing

    /// Save `tab` under `name`. `nil` = the name is empty or there is nothing to save (no pane), or the list is full.
    @discardableResult
    public mutating func add(name: String, tab: TabState, id: String = UUID().uuidString) -> TerminalSetup? {
        guard let name = Self.cleaned(name), items.count < Self.maxItems, !items.contains(where: { $0.id == id }) else { return nil }
        let setup = TerminalSetup(id: id, name: name, tab: tab.setupSnapshot)
        items.append(setup)
        return setup
    }

    @discardableResult
    public mutating func rename(id: String, to name: String) -> Bool {
        guard let name = Self.cleaned(name), let at = items.firstIndex(where: { $0.id == id }), items[at].name != name else { return false }
        items[at].name = name
        return true
    }

    /// "Update with This Tab": the setup now holds the arrangement of `tab`.
    @discardableResult
    public mutating func update(id: String, from tab: TabState) -> Bool {
        guard let at = items.firstIndex(where: { $0.id == id }) else { return false }
        let snapshot = tab.setupSnapshot
        guard items[at].tab != snapshot else { return false }
        items[at].tab = snapshot
        return true
    }

    @discardableResult
    public mutating func remove(id: String) -> Bool {
        guard let at = items.firstIndex(where: { $0.id == id }) else { return false }
        items.remove(at: at)
        return true
    }

    /// Folders got another name or place: the setups open where they are now (X28; they opened the nearest folder that was left). `true` when
    /// one of them is concerned.
    @discardableResult
    public mutating func followMoves(_ moves: [PathMove]) -> Bool {
        let table = PathMoveTable(moves)
        guard !table.isEmpty else { return false }
        let before = items
        for item in items.indices {
            for pane in items[item].tab.panes.indices { items[item].tab.panes[pane].followMoves(table) }
        }
        return items != before
    }
}

extension SessionPane {
    fileprivate mutating func followMoves(_ moves: PathMoveTable) {
        func follow(_ path: String) -> String { moves.destination(of: path) ?? path }
        path = follow(path)
        history = history.map(follow)
        selection = selection.map(follow)
        anchor = anchor.map(follow)
        if let split = terminalSplit { terminalSplit?.folders = split.folders.mapValues(follow) }
    }
}

// MARK: the tab ↔ a setup

extension TabState {
    /// The arrangement of this tab in the session's encoding, without what is about this moment: history, selection and the setup id.
    /// A file pane keeps its folder, view mode, sort and hidden flag; a terminal pane its folder, its split tree with the shares, each
    /// shell's folder and which shell has the keyboard.
    public var setupSnapshot: SessionTab {
        var saved = sessionSnapshot
        saved.panes = saved.panes.map { pane in
            SessionPane(
                path: pane.path, viewMode: pane.viewMode, sort: pane.sort, showHidden: pane.showHidden, partner: pane.partner,
                terminalSplit: pane.terminalSplit)
        }
        saved.setupID = nil
        return saved
    }

    /// The tab a setup opens as: new ids for every pane and every shell (a setup can be open twice), the setup remembered. `nil` when
    /// the setup holds no pane.
    public init?(restoringSetup setup: TerminalSetup) {
        guard var tab = TabState(restoring: setup.tab) else { return nil }
        tab.setupID = setup.id
        self = tab
    }

    /// This tab turned into `setup` ("Open Here"): the tab keeps its identity, and its file panes are kept and navigate to the setup's
    /// folders — the i-th file pane of the setup is the i-th file pane the tab has, so its history (Back) and its view carry on — while
    /// the terminals are the setup's, new. Panes the tab has too many of are gone, too few are new ones.
    public func becoming(_ setup: TerminalSetup) -> TabState? {
        guard let target = TabState(restoringSetup: setup) else { return nil }
        var next = target
        let live = filePanes
        var taken: [PaneID: PaneID] = [:]  // the id the setup's pane got → the live pane that took its place
        var index = 0
        for at in next.panes.indices where next.panes[at].listsFolder {
            defer { index += 1 }
            guard live.indices.contains(index) else { continue }
            let wanted = next.panes[at]
            var kept = live[index]
            kept.navigate(to: wanted.path)
            kept.viewMode = wanted.viewMode
            kept.sort = wanted.sort
            kept.showHidden = wanted.showHidden
            taken[wanted.id] = kept.id
            next.panes[at] = kept
        }
        for at in next.panes.indices {
            if let partner = next.panes[at].partner, let kept = taken[partner] { next.panes[at].partner = kept }
        }
        if let active = taken[next.activePaneID] { next.activePaneID = active }
        return TabState(id: id, panes: next.panes, activePaneID: next.activePaneID, layout: next.layout, split: next.split, setupID: setup.id)
    }

    /// The panes a tab turned into `setup` would no longer have (the terminals it would end), for the question before it is replaced.
    public func panesEnded(becoming next: TabState) -> [PaneID] {
        let kept = Set(next.panes.map(\.id))
        return panes.map(\.id).filter { !kept.contains($0) }
    }
}

extension BrowserState {
    /// Replace the active tab by `tab` ("Open Here"): which panes came and which went, for the model to bind and let go.
    @discardableResult
    public mutating func replaceActiveTab(with tab: TabState) -> TabState.PaneChange {
        let before = Set(activeTab.panes.map(\.id))
        let after = Set(tab.panes.map(\.id))
        let change = TabState.PaneChange(
            added: tab.panes.map(\.id).filter { !before.contains($0) }, removed: activeTab.panes.map(\.id).filter { !after.contains($0) })
        mutateTab(activeTabID) { $0 = tab }
        return change
    }

    /// Remember (`nil`: forget) which setup the active tab is.
    public mutating func setSetupID(_ id: String?) {
        mutateTab(activeTabID) { $0.setupID = id }
    }
}

// MARK: the chips

/// Which chips of the footer's strip are shown when they do not all fit, and which go behind the "»" menu.
public enum TerminalSetupChipFit {
    /// The indices of the chips shown, in order. `widths` are the chips' natural widths, `available` the room for them (and the "»"
    /// button, `overflow`, when some are left out), `gap` the space between two. The chip at `selected` is always shown while at least
    /// one fits: when it is further along than the room reaches, it takes the place of the last chip shown.
    public static func visible(widths: [Double], available: Double, overflow: Double, gap: Double, selected: Int?) -> [Int] {
        guard !widths.isEmpty else { return [] }
        func total(_ indices: some Sequence<Int>) -> Double {
            let sizes = indices.map { widths[$0] }
            return sizes.reduce(0, +) + gap * Double(max(sizes.count - 1, 0))
        }
        if total(widths.indices) <= available { return Array(widths.indices) }
        let room = available - overflow - gap
        var shown: [Int] = []
        for index in widths.indices {
            guard total(shown + [index]) <= room else { break }
            shown.append(index)
        }
        if let selected, widths.indices.contains(selected), !shown.contains(selected) {
            // the selected chip stays in sight: it takes the place of the last ones shown, as many as it needs
            var kept = shown
            while !kept.isEmpty, total(kept + [selected]) > room { kept.removeLast() }
            if total(kept + [selected]) <= room { return (kept + [selected]).sorted() }
            return shown  // not even the selected chip fits next to the "»": nothing better to show
        }
        return shown
    }
}

// MARK: has the tab moved away from its setup? (TM8)

/// The STRUCTURE of a tab, which is what "Update Setup" watches: the layout and the divider shares, which panes are files and which are
/// terminals, and each terminal's split tree (axes and shares, shells by reading order). Folders — a file pane's, a shell's — view mode,
/// sort and the hidden flag are not in it: browsing moves the folders all the time (a terminal follows its file pane), and that must not
/// make the button permanent noise. Ids are labels, and the keyboard's place, history and selection are about this moment.
/// (What "Update Setup" SAVES is everything, folders included: `TerminalSetups.update`.)
public struct SetupArrangement: Equatable, Sendable {
    public struct Pane: Equatable, Sendable {
        var isTerminal: Bool
        var tree: TerminalSplitTree?
    }

    var layout: String
    var col: Int
    var row: Int
    var panes: [Pane]

    /// Shares are compared by the thousandth: the screen never shows more, and a float that went through JSON must not look like a change.
    static func thousandths(_ share: Double) -> Int { Int((share * 1000).rounded()) }

    init(layout: String, split: SplitSizes, panes: [Pane]) {
        self.layout = layout
        col = Self.thousandths(split.col)
        row = Self.thousandths(split.row)
        self.panes = panes
    }
}

extension TerminalSplit {
    /// The tree alone: shells named by reading order, shares rounded to the thousandth. `nil` for a split that is only the pane's single shell.
    func structure() -> TerminalSplitTree? {
        let leaves = tree.leaves
        guard leaves.count > 1 else { return nil }
        var names: [TerminalShellID: TerminalShellID] = [:]
        for (index, id) in leaves.enumerated() { names[id] = TerminalShellID("shell-\(index)") }
        func rename(_ node: TerminalSplitTree) -> TerminalSplitTree {
            switch node {
            case .leaf(let id): return .leaf(names[id] ?? id)
            case .split(let axis, let share, let first, let second):
                let rounded = Double(SetupArrangement.thousandths(share)) / 1000
                return .split(axis: axis, share: rounded, first: rename(first), second: rename(second))
            }
        }
        return rename(tree)
    }
}

extension TabState {
    /// The structure of this tab, cheaply (no history, no selection, no folder): `setupArrangement == setup.tab.setupArrangement` says it is the setup's.
    public var setupArrangement: SetupArrangement {
        SetupArrangement(
            layout: layout.rawValue, split: split,
            panes: panes.map { SetupArrangement.Pane(isTerminal: $0.isTerminal, tree: $0.isTerminal ? $0.terminalSplit?.structure() : nil) })
    }
}

extension SessionTab {
    /// The structure a saved tab holds, as `TabState.setupArrangement` would read it from the tab it opens as.
    public var setupArrangement: SetupArrangement {
        SetupArrangement(
            layout: layout, split: split,
            panes: panes.map {
                let isTerminal = $0.viewMode == PaneViewMode.terminal
                return SetupArrangement.Pane(isTerminal: isTerminal, tree: isTerminal ? $0.terminalSplit?.structure() : nil)
            })
    }
}

extension TerminalSetup {
    /// Has `tab` — which is this setup, or was opened from it — changed in structure (layout, panes, splits, dividers) since it was saved?
    /// Cheap: it is asked on every look at the footer. A folder, a view or a sort alone is no change.
    public func differs(from tab: TabState) -> Bool { tab.setupArrangement != self.tab.setupArrangement }
}
