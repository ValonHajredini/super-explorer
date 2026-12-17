import Foundation

// Split panes (SP1): a tab shows one, two or four panes (Hap's E9). The rules live here, pure and unit-tested
// (`SplitLayoutTests`): which panes a layout change keeps, what a new pane copies, who is active after a close, which pane
// lies where, and the maths of the dividers. The app side (`Features/SplitView`) only draws what these say.

// MARK: layouts

extension TabLayout {
    /// How many panes the layout shows (a grid may hold three while one of its four was closed).
    public var paneCount: Int {
        switch self {
        case .single: 1
        case .right, .down: 2
        case .quad: 4
        }
    }

    /// The layout a tab with `count` panes can have: `preferred` when it fits. A saved tab whose layout and panes disagree (a
    /// damaged or hand-edited file) comes back as one that makes sense — never a grid with one pane or a split with four.
    public static func fitting(paneCount count: Int, preferring preferred: TabLayout) -> TabLayout {
        switch count {
        case ...1: return .single
        case 2: return preferred == .down ? .down : .right
        default: return .quad
        }
    }
}

/// Where the dividers of a split tab sit: the share (0…1) of the first column and of the first row. Hap's `SplitSizes`.
/// In a grid the column divider is ONE line through both rows, so one share serves both.
public struct SplitSizes: Equatable, Sendable, Codable {
    public var col: Double
    public var row: Double

    public static let equal = SplitSizes(col: 0.5, row: 0.5)

    public init(col: Double = 0.5, row: Double = 0.5) {
        self.col = Self.sane(col)
        self.row = Self.sane(row)
    }

    /// A damaged file must never make a pane of no width: a share outside the open range, or not a number, is the middle.
    static func sane(_ share: Double) -> Double { share.isFinite && share > 0 && share < 1 ? share : 0.5 }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            col: (try? c.decodeIfPresent(Double.self, forKey: .col)) ?? 0.5,
            row: (try? c.decodeIfPresent(Double.self, forKey: .row)) ?? 0.5)
    }
}

// MARK: where the panes lie

/// The grid a layout makes of a tab's panes: `rows` of pane ids, each row left to right. A split right is one row of two, a split
/// down two rows of one, a grid two rows of two — or, with three panes (one of four was closed), two on top and one spanning the
/// bottom (Hap's E9.2).
public struct SplitShape: Equatable, Sendable {
    public let rows: [[PaneID]]

    public init(layout: TabLayout, panes: [PaneID]) {
        let panes = Array(panes.prefix(4))
        switch (layout, panes.count) {
        case (_, 0): rows = []
        case (_, 1): rows = [panes]
        case (.down, _): rows = panes.prefix(2).map { [$0] }
        case (.quad, 3): rows = [[panes[0], panes[1]], [panes[2]]]
        case (.quad, 4): rows = [[panes[0], panes[1]], [panes[2], panes[3]]]
        default: rows = [Array(panes.prefix(2))]  // right; a grid or a single that holds two panes is a split right
        }
    }

    /// Every pane, in reading order (row by row) — which is also their numbers 1…4.
    public var ids: [PaneID] { rows.flatMap { $0 } }
    public var rowCount: Int { rows.count }
    public var columnCount: Int { rows.map(\.count).max() ?? 0 }
    /// A vertical divider: some row holds two panes side by side.
    public var hasColumnDivider: Bool { columnCount > 1 }
    /// A horizontal divider: the panes are stacked.
    public var hasRowDivider: Bool { rows.count > 1 }

    /// The pane after `id` in reading order, wrapping from the last to the first (Tab); nil when there is only one pane.
    public func next(after id: PaneID) -> PaneID? { step(from: id, by: 1) }
    /// The pane before `id` in reading order, wrapping from the first to the last (⇧Tab).
    public func previous(before id: PaneID) -> PaneID? { step(from: id, by: -1) }

    private func step(from id: PaneID, by delta: Int) -> PaneID? {
        let all = ids
        guard all.count > 1, let i = all.firstIndex(of: id) else { return nil }
        return all[(i + delta + all.count) % all.count]
    }
}

// MARK: changing a tab's layout

extension TabState {
    /// What a layout change or a close did to the panes: the ones that came (a new pane needs its listing) and the ones that went
    /// (their listing and scroll memory are let go).
    public struct PaneChange: Equatable, Sendable {
        public var added: [PaneID] = []
        public var removed: [PaneID] = []
        public var isEmpty: Bool { added.isEmpty && removed.isEmpty }
    }

    public var shape: SplitShape { SplitShape(layout: layout, panes: panes.map(\.id)) }

    /// The panes a layout with `target` panes keeps when a tab shrinks: the active pane plus the earliest others, in their original
    /// order (Hap's `keptPanes`).
    public static func keptPanes(_ ids: [PaneID], active: PaneID, target: Int) -> [PaneID] {
        var keep: Set<PaneID> = [active]
        for id in ids where keep.count < target { keep.insert(id) }
        return ids.filter(keep.contains)
    }

    /// Switch to `wanted`. More panes are needed: each new one is a copy of the ACTIVE pane — its folder, view, sort and hidden flag (no
    /// history, no selection) — appended after the others. Fewer: the active pane stays, plus the earliest others. The active pane
    /// never changes (going back to Single keeps the one you were in).
    @discardableResult
    public mutating func setLayout(_ wanted: TabLayout) -> PaneChange {
        var change = PaneChange()
        let target = wanted.paneCount
        if panes.count > target {
            let keep = Set(Self.keptPanes(panes.map(\.id), active: activePaneID, target: target))
            change.removed = panes.map(\.id).filter { !keep.contains($0) }
            panes.removeAll { !keep.contains($0.id) }
        } else if panes.count < target {
            // beside a terminal the new panes copy a FILE pane (more terminals are asked for, never a side effect)
            let model = activePane.listsFolder ? activePane : filePanes.first ?? activePane
            let mode = model.listsFolder ? model.viewMode : "list"
            for _ in panes.count..<target {
                let pane = PaneState(path: model.path, viewMode: mode, sort: model.sort, showHidden: model.showHidden)
                panes.append(pane)
                change.added.append(pane.id)
            }
        }
        layout = wanted
        return change
    }

    /// Close a pane (never the last one). A split of two becomes single; a grid of four keeps its grid with three panes; a grid of
    /// three becomes a split right when the pane that spanned the bottom went, else a split down. When the closed pane was the active
    /// one, the pane before it in reading order is (the first, when it was the first): the neighbour that stays where it was.
    @discardableResult
    public mutating func closePane(_ id: PaneID) -> PaneChange? {
        guard panes.count > 1, let index = panes.firstIndex(where: { $0.id == id }) else { return nil }
        panes.remove(at: index)
        switch (panes.count, layout) {
        case (1, _): layout = .single
        case (2, .quad): layout = index == 2 ? .right : .down
        default: break
        }
        if activePaneID == id { activePaneID = panes[max(0, index - 1)].id }
        return PaneChange(added: [], removed: [id])
    }

    /// Make a pane active (only one this tab has).
    public mutating func activate(_ id: PaneID) {
        if panes.contains(where: { $0.id == id }) { activePaneID = id }
    }
}

extension BrowserState {
    /// The active tab's layout (the shell's tab IS the one native window tab: see `BrowserModel`).
    @discardableResult
    public mutating func setLayout(_ layout: TabLayout) -> TabState.PaneChange {
        var change = TabState.PaneChange()
        mutateTab(activeTabID) { change = $0.setLayout(layout) }
        return change
    }

    @discardableResult
    public mutating func closePane(_ id: PaneID) -> TabState.PaneChange? {
        guard let tab = tab(containing: id) else { return nil }
        var change: TabState.PaneChange?
        mutateTab(tab.id) { change = $0.closePane(id) }
        return change
    }

    /// Where the active tab's dividers sit.
    public mutating func setSplitSizes(_ sizes: SplitSizes) {
        mutateTab(activeTabID) { $0.split = sizes }
    }
}

// MARK: the dividers

public enum SplitMetrics {
    /// A pane never gets narrower / lower than this (Hap's `MIN_PANE_WIDTH` / `MIN_PANE_HEIGHT`): a list needs its Name column.
    public static let minPaneWidth: Double = 240
    public static let minPaneHeight: Double = 160

    /// The content area a layout needs at the least (the window's minimum grows with it): every column / row at its minimum plus
    /// the dividers between them.
    public static func minimumSize(of shape: SplitShape, dividerThickness: Double) -> (width: Double, height: Double) {
        minimumSize(of: shape, dividerThickness: dividerThickness) { _ in (minPaneWidth, minPaneHeight) }
    }

    /// The same when some panes need more than the standard minimum (a terminal pane that holds many shells, TM3): a column is as wide as
    /// its widest pane needs, a row as high as its highest, and a pane that spans the grid (the third pane of three) needs its own width.
    public static func minimumSize(
        of shape: SplitShape, dividerThickness: Double, pane: (PaneID) -> (width: Double, height: Double)
    ) -> (width: Double, height: Double) {
        guard !shape.rows.isEmpty else { return (minPaneWidth, minPaneHeight) }
        let (firstColumn, secondColumn) = sides(of: shape, vertical: true, pane: pane)
        var width = shape.columnCount > 1 ? firstColumn + dividerThickness + secondColumn : firstColumn
        for row in shape.rows where row.count == 1 { width = max(width, pane(row[0]).width) }
        let heights = shape.rows.map { row in row.map { pane($0).height }.max() ?? minPaneHeight }
        let height = heights.reduce(0, +) + Double(heights.count - 1) * dividerThickness
        return (width, height)
    }

    /// What each side of the grid's vertical divider (`vertical`: the first and the second column) or of its horizontal one (the first
    /// and the second row) needs: the largest minimum of the panes on that side. Used by the dividers, so a drag, a key and a window
    /// resize all keep every pane at what it needs.
    public static func sides(
        of shape: SplitShape, vertical: Bool, pane: (PaneID) -> (width: Double, height: Double)
    ) -> (first: Double, second: Double) {
        if vertical {
            let pairs = shape.rows.filter { $0.count >= 2 }
            let first = pairs.map { pane($0[0]).width }.max() ?? shape.rows.first.flatMap { $0.first }.map { pane($0).width } ?? minPaneWidth
            let second = pairs.map { pane($0[1]).width }.max() ?? minPaneWidth
            return (first, second)
        }
        func height(_ index: Int) -> Double { shape.rows.indices.contains(index) ? (shape.rows[index].map { pane($0).height }.max() ?? minPaneHeight) : minPaneHeight }
        return (height(0), height(1))
    }
}

/// The share of the first of two panes, as a divider drag, a key or a window resize moves it (Hap's `sizes.ts`).
public enum SplitRatio {
    /// One arrow key on a divider moves it by 2 % of the space.
    public static let keyStep = 0.02
    private static let places = 10_000.0

    /// The shares the first of two panes may have so that both keep at least `min` of `available`. Shares keep four decimals (a
    /// clean saved file); the bounds round inwards so that stays true. Too little room for two minimum panes: the middle.
    public static func bounds(available: Double, min: Double) -> (lo: Double, hi: Double) {
        bounds(available: available, first: min, second: min)
    }

    /// The same when the two sides need different room (a terminal pane with many shells beside a list).
    public static func bounds(available: Double, first: Double, second: Double) -> (lo: Double, hi: Double) {
        guard available >= first + second else { return (0.5, 0.5) }
        return ((first / available * places).rounded(.up) / places, ((1 - second / available) * places).rounded(.down) / places)
    }

    public static func clamp(_ ratio: Double, available: Double, min: Double) -> Double {
        clamp(ratio, available: available, first: min, second: min)
    }

    public static func clamp(_ ratio: Double, available: Double, first: Double, second: Double) -> Double {
        let (lo, hi) = bounds(available: available, first: first, second: second)
        return Swift.min(hi, Swift.max(lo, (ratio * places).rounded() / places))
    }

    /// The share after dragging a divider `deltaPx` from where it was when the drag began.
    public static func dragged(start: Double, deltaPx: Double, available: Double, min: Double) -> Double {
        guard available > 0 else { return start }
        return clamp(start + deltaPx / available, available: available, min: min)
    }

    public enum Step: Sendable { case less, more, smallest, largest }

    /// The share after a key on a divider (an arrow = 2 %, Home / End = the smallest / largest the minimums allow).
    public static func stepped(_ current: Double, _ step: Step, available: Double, min: Double) -> Double {
        stepped(current, step, available: available, first: min, second: min)
    }

    public static func stepped(_ current: Double, _ step: Step, available: Double, first: Double, second: Double) -> Double {
        let (lo, hi) = bounds(available: available, first: first, second: second)
        switch step {
        case .less: return clamp(current - keyStep, available: available, first: first, second: second)
        case .more: return clamp(current + keyStep, available: available, first: first, second: second)
        case .smallest: return lo
        case .largest: return hi
        }
    }

    /// The share as a whole percent (VoiceOver's value).
    public static func percent(_ ratio: Double) -> Int { Int((ratio * 100).rounded()) }
}
