import Foundation

// Split the terminal as often as you like (TM3). One terminal PANE holds a tree of shells: a leaf is one shell, a split puts two
// subtrees side by side (`columns`) or on top of each other (`rows`). The tab's own layout (SP1: one, two or four panes) is not
// touched — this tree lives INSIDE the terminal pane. Everything here is pure and unit-tested (`TerminalSplitTests`); the app side
// (`Features/Terminal`) only draws what the tree says.

/// One shell of a terminal pane. The pane's own first shell has the pane's id (`init(pane:)`), so everything TM1 / TM2 keyed by pane
/// id (the shell, the follow rule, the session file) is that shell's; the shells made by a split get ids of their own.
public struct TerminalShellID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String = UUID().uuidString) { self.raw = raw }
    public init(pane: PaneID) { raw = pane.raw }
    public var description: String { raw }
}

/// How a split lays its two halves out: `columns` side by side (a vertical divider; the first is the left one), `rows` on top of
/// each other (a horizontal divider; the first is the upper one).
public enum TerminalSplitAxis: String, Sendable, Codable, CaseIterable {
    case columns, rows
}

public enum TerminalDirection: String, Sendable, CaseIterable {
    case left, right, up, down
}

/// Where a split sits in the tree: from the root, `0` = into the first half, `1` = into the second.
public typealias TerminalSplitPath = [Int]

/// What a split of a terminal is limited by (and what a restored file is limited to).
public enum TerminalSplitLimits {
    /// A shell keeps at least this much room — decision: 160 × 80 pt is about 22 columns × 5 rows of the 12 pt text, the least in which
    /// a prompt, a command and its answer still read as a terminal. A split that would leave either half smaller is refused (a quiet
    /// beep), so there is no fixed count of shells: a big window holds as many as fit.
    public static let minimumWidth: Double = 160
    public static let minimumHeight: Double = 80
    /// The strip above a pane's content (`PaneHeaderView.height`): a terminal pane needs its shells' room below it.
    public static let paneStripHeight: Double = 28
    /// A divider is a hairline (a stock `.thin` split view).
    public static let dividerThickness: Double = 1
    /// Reading a saved file or a damaged one never builds a tree of more than this many shells, nor deeper than `maxRestoredDepth`.
    public static let maxRestoredLeaves = 512
    public static let maxRestoredDepth = 128

    /// Can a shell that is `width` × `height` pt be split along `axis`, both halves keeping the minimum?
    public static func canSplit(width: Double, height: Double, axis: TerminalSplitAxis) -> Bool {
        guard width.isFinite, height.isFinite else { return false }
        switch axis {
        case .columns: return width - dividerThickness >= 2 * minimumWidth && height >= minimumHeight
        case .rows: return height - dividerThickness >= 2 * minimumHeight && width >= minimumWidth
        }
    }
}

/// The shells of one terminal pane, laid out by splits. A leaf is a shell; a split has a `share` (0…1, how much of the room the
/// FIRST half gets; a damaged number reads 0.5) and two halves.
public indirect enum TerminalSplitTree: Equatable, Sendable {
    case leaf(TerminalShellID)
    case split(axis: TerminalSplitAxis, share: Double, first: TerminalSplitTree, second: TerminalSplitTree)

    /// A share that makes sense: inside the open range 0…1, else the middle.
    public static func sane(_ share: Double) -> Double { SplitSizes.sane(share) }

    // MARK: reading

    /// Every shell in reading order (the first half before the second, so left to right and top to bottom). Iterative: a tree of any
    /// depth is read without growing the stack.
    public var leaves: [TerminalShellID] {
        var out: [TerminalShellID] = []
        var pending: [TerminalSplitTree] = [self]
        while let node = pending.popLast() {
            switch node {
            case .leaf(let id): out.append(id)
            case .split(_, _, let first, let second): pending.append(second); pending.append(first)
            }
        }
        return out
    }

    public var leafCount: Int {
        var count = 0
        var pending: [TerminalSplitTree] = [self]
        while let node = pending.popLast() {
            switch node {
            case .leaf: count += 1
            case .split(_, _, let first, let second): pending.append(first); pending.append(second)
            }
        }
        return count
    }

    /// The most splits between the root and a shell: 0 for a single shell.
    public var depth: Int {
        var deepest = 0
        var pending: [(TerminalSplitTree, Int)] = [(self, 0)]
        while let (node, level) = pending.popLast() {
            deepest = max(deepest, level)
            if case .split(_, _, let first, let second) = node {
                pending.append((first, level + 1))
                pending.append((second, level + 1))
            }
        }
        return deepest
    }

    public func contains(_ shell: TerminalShellID) -> Bool { leaves.contains(shell) }

    /// The splits, parents before children, first half before second: where each is and how it is set.
    public var splits: [(path: TerminalSplitPath, axis: TerminalSplitAxis, share: Double)] {
        var out: [(TerminalSplitPath, TerminalSplitAxis, Double)] = []
        var pending: [(TerminalSplitTree, TerminalSplitPath)] = [(self, [])]
        while let (node, path) = pending.popLast() {
            guard case .split(let axis, let share, let first, let second) = node else { continue }
            out.append((path, axis, share))
            pending.append((second, path + [1]))
            pending.append((first, path + [0]))
        }
        return out
    }

    /// The same tree with every shell's place forgotten: only the splits' axes and nesting (the view rebuilds when this changes,
    /// and only moves dividers when just a share did).
    public var structure: String {
        switch self {
        case .leaf(let id): return id.raw
        case .split(let axis, _, let first, let second): return "(\(axis == .columns ? "c" : "r") \(first.structure) \(second.structure))"
        }
    }

    // MARK: changing it

    /// `shell` split along `axis`: a new shell, `new`, is the second half (right of it / below it) and the two share the room
    /// equally. `nil` when `shell` is not in the tree or `new` already is.
    public func splitting(_ shell: TerminalShellID, along axis: TerminalSplitAxis, new: TerminalShellID, share: Double = 0.5) -> TerminalSplitTree? {
        guard contains(shell), !contains(new) else { return nil }
        return replacing(shell) { .split(axis: axis, share: Self.sane(share), first: $0, second: .leaf(new)) }
    }

    /// `shell` closed: its sibling takes its room. `successor` is the shell the keyboard goes to when the closed one had it — the one
    /// that lay next to it: the sibling's last shell when the closed one was the second half, its first shell when it was the first.
    /// `nil` when `shell` is not in the tree or is its only shell (the pane closes instead).
    public func closing(_ shell: TerminalShellID) -> (tree: TerminalSplitTree, successor: TerminalShellID)? {
        guard case .split = self, contains(shell) else { return nil }
        return closed(shell)
    }

    private func closed(_ shell: TerminalShellID) -> (tree: TerminalSplitTree, successor: TerminalShellID)? {
        guard case .split(let axis, let share, let first, let second) = self else { return nil }
        if case .leaf(let id) = first, id == shell, let successor = second.leaves.first { return (second, successor) }
        if case .leaf(let id) = second, id == shell, let successor = first.leaves.last { return (first, successor) }
        if first.contains(shell), let inner = first.closed(shell) {
            return (.split(axis: axis, share: share, first: inner.tree, second: second), inner.successor)
        }
        if second.contains(shell), let inner = second.closed(shell) {
            return (.split(axis: axis, share: share, first: first, second: inner.tree), inner.successor)
        }
        return nil
    }

    private func replacing(_ shell: TerminalShellID, with make: (TerminalSplitTree) -> TerminalSplitTree) -> TerminalSplitTree {
        switch self {
        case .leaf(let id): return id == shell ? make(self) : self
        case .split(let axis, let share, let first, let second):
            return .split(axis: axis, share: share, first: first.replacing(shell, with: make), second: second.replacing(shell, with: make))
        }
    }

    /// The split at `path` set to `share` (the nearest sane number). `nil` when no split is there.
    public func settingShare(at path: TerminalSplitPath, to share: Double) -> TerminalSplitTree? {
        guard case .split(let axis, let old, let first, let second) = self else { return nil }
        guard let step = path.first else { return .split(axis: axis, share: Self.sane(share), first: first, second: second) }
        if step == 0, let inner = first.settingShare(at: Array(path.dropFirst()), to: share) {
            return .split(axis: axis, share: old, first: inner, second: second)
        }
        if step == 1, let inner = second.settingShare(at: Array(path.dropFirst()), to: share) {
            return .split(axis: axis, share: old, first: first, second: inner)
        }
        return nil
    }

    public func share(at path: TerminalSplitPath) -> Double? {
        guard case .split(_, let share, let first, let second) = self else { return nil }
        guard let step = path.first else { return share }
        return (step == 0 ? first : second).share(at: Array(path.dropFirst()))
    }

    /// Every shell the same size: a run of splits along one axis shares its room by the number of shells in it (three side by side get a
    /// third each, not a half, a quarter and a quarter).
    public func equalized() -> TerminalSplitTree {
        guard case .split(let axis, _, let first, let second) = self else { return self }
        let a = first.run(along: axis), b = second.run(along: axis)
        return .split(axis: axis, share: Self.sane(Double(a) / Double(a + b)), first: first.equalized(), second: second.equalized())
    }

    /// How many shells this half counts for along `axis`: its own shells when it splits along the same axis, else it is one.
    private func run(along axis: TerminalSplitAxis) -> Int {
        guard case .split(let own, _, let first, let second) = self, own == axis else { return 1 }
        return first.run(along: axis) + second.run(along: axis)
    }

    // MARK: room

    /// The room this tree needs so that every shell keeps `TerminalSplitLimits`' minimum: side by side add up their widths (and a
    /// hairline), on top of each other their heights, and the other axis is the larger of the two.
    public var minimumSize: (width: Double, height: Double) {
        guard case .split(let axis, _, let first, let second) = self else {
            return (TerminalSplitLimits.minimumWidth, TerminalSplitLimits.minimumHeight)
        }
        let a = first.minimumSize, b = second.minimumSize
        switch axis {
        case .columns: return (a.width + TerminalSplitLimits.dividerThickness + b.width, max(a.height, b.height))
        case .rows: return (max(a.width, b.width), a.height + TerminalSplitLimits.dividerThickness + b.height)
        }
    }

    /// The share of the first half after a drag, a key or a window resize: kept inside what both halves need (`minimumSize` along the
    /// split's axis), four decimals like `SplitRatio`. Too little room for both: the middle.
    public static func clampedShare(_ share: Double, available: Double, firstMinimum: Double, secondMinimum: Double) -> Double {
        let places = 10_000.0
        guard available.isFinite, available >= firstMinimum + secondMinimum, share.isFinite else { return 0.5 }
        let lo = (firstMinimum / available * places).rounded(.up) / places
        let hi = ((1 - secondMinimum / available) * places).rounded(.down) / places
        return min(hi, max(lo, (share * places).rounded() / places))
    }

    // MARK: moving between shells

    /// The shell after `shell` in reading order, wrapping from the last to the first; `nil` with one shell.
    public func next(after shell: TerminalShellID) -> TerminalShellID? { step(from: shell, by: 1) }
    /// The shell before `shell` in reading order, wrapping from the first to the last.
    public func previous(before shell: TerminalShellID) -> TerminalShellID? { step(from: shell, by: -1) }

    private func step(from shell: TerminalShellID, by delta: Int) -> TerminalShellID? {
        let all = leaves
        guard all.count > 1, let i = all.firstIndex(of: shell) else { return nil }
        return all[(i + delta + all.count) % all.count]
    }

    /// Where each shell lies in a 1 × 1 square, by the shares: x and y from the top-left, as fractions.
    public var layout: [(shell: TerminalShellID, x: Double, y: Double, width: Double, height: Double)] {
        var out: [(TerminalShellID, Double, Double, Double, Double)] = []
        var pending: [(TerminalSplitTree, Double, Double, Double, Double)] = [(self, 0, 0, 1, 1)]
        while let (node, x, y, w, h) = pending.popLast() {
            switch node {
            case .leaf(let id): out.append((id, x, y, w, h))
            case .split(let axis, let share, let first, let second):
                let s = Self.sane(share)
                if axis == .columns {
                    pending.append((second, x + w * s, y, w * (1 - s), h))
                    pending.append((first, x, y, w * s, h))
                } else {
                    pending.append((second, x, y + h * s, w, h * (1 - s)))
                    pending.append((first, x, y, w, h * s))
                }
            }
        }
        return out.map { (shell: $0.0, x: $0.1, y: $0.2, width: $0.3, height: $0.4) }
    }

    /// The shell next to `shell` in that direction: the one whose edge is nearest across the shared border, the one that overlaps most
    /// when several touch it, the earlier in reading order after that. `nil` at the edge of the pane (no wrapping).
    public func neighbour(of shell: TerminalShellID, _ direction: TerminalDirection) -> TerminalShellID? {
        let rects = layout
        guard let origin = rects.first(where: { $0.shell == shell }) else { return nil }
        let epsilon = 1e-9
        var best: (id: TerminalShellID, gap: Double, overlap: Double)?
        for other in rects where other.shell != shell {
            let gap: Double, overlap: Double
            switch direction {
            case .right:
                gap = other.x - (origin.x + origin.width)
                overlap = min(origin.y + origin.height, other.y + other.height) - max(origin.y, other.y)
            case .left:
                gap = origin.x - (other.x + other.width)
                overlap = min(origin.y + origin.height, other.y + other.height) - max(origin.y, other.y)
            case .down:
                gap = other.y - (origin.y + origin.height)
                overlap = min(origin.x + origin.width, other.x + other.width) - max(origin.x, other.x)
            case .up:
                gap = origin.y - (other.y + other.height)
                overlap = min(origin.x + origin.width, other.x + other.width) - max(origin.x, other.x)
            }
            guard gap > -epsilon, overlap > epsilon else { continue }
            if let b = best {
                if gap < b.gap - epsilon || (abs(gap - b.gap) <= epsilon && overlap > b.overlap + epsilon) { best = (other.shell, gap, overlap) }
            } else {
                best = (other.shell, gap, overlap)
            }
        }
        return best?.id
    }
}

// MARK: saved and read back

extension TerminalSplitTree: Codable {
    private enum CodingKeys: String, CodingKey { case shell, axis, share, first, second }

    public init(from decoder: any Decoder) throws {
        var budget = 2 * TerminalSplitLimits.maxRestoredLeaves
        self = try Self.read(decoder, depth: 0, budget: &budget)
    }

    /// A damaged tree is an error (the pane then has one shell), never a crash: the depth and the size are bounded, a share that is
    /// no number reads 0.5.
    private static func read(_ decoder: any Decoder, depth: Int, budget: inout Int) throws -> TerminalSplitTree {
        guard depth <= TerminalSplitLimits.maxRestoredDepth, budget > 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "the terminal split is too big"))
        }
        budget -= 1
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let shell = try c.decodeIfPresent(String.self, forKey: .shell) { return .leaf(TerminalShellID(shell)) }
        let axis = try c.decode(TerminalSplitAxis.self, forKey: .axis)
        let share = (try? c.decodeIfPresent(Double.self, forKey: .share)) ?? 0.5
        let first = try read(try c.superDecoder(forKey: .first), depth: depth + 1, budget: &budget)
        let second = try read(try c.superDecoder(forKey: .second), depth: depth + 1, budget: &budget)
        return .split(axis: axis, share: sane(share), first: first, second: second)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .leaf(let id): try c.encode(id.raw, forKey: .shell)
        case .split(let axis, let share, let first, let second):
            try c.encode(axis, forKey: .axis)
            try c.encode(share, forKey: .share)
            try c.encode(first, forKey: .first)
            try c.encode(second, forKey: .second)
        }
    }
}

/// The shells of a terminal pane that has been split (`PaneState.terminalSplit`; `nil` = one shell, exactly TM1's pane).
public struct TerminalSplit: Equatable, Sendable, Codable {
    public var tree: TerminalSplitTree
    /// The shell that has the keyboard when the pane does.
    public var focused: TerminalShellID
    /// The pane's own shell — the only one that follows the file pane beside the terminal (TM2), whose folder is the pane's `path`.
    /// It is the shell with the pane's id until that shell is closed while others live; then the first of the others, in reading
    /// order, takes over (`PaneState.closeShell`).
    public var primary: TerminalShellID
    /// Where each shell OTHER than the primary is (the primary's folder is the pane's `path`), real or spelled paths, by shell id.
    public var folders: [String: String]

    public init(tree: TerminalSplitTree, focused: TerminalShellID, primary: TerminalShellID, folders: [String: String] = [:]) {
        self.tree = tree
        self.focused = focused
        self.primary = primary
        self.folders = folders
    }

    private enum CodingKeys: String, CodingKey { case tree, focused, primary, folders }

    /// Only the tree is needed; a missing or unknown shell for the focus or the primary is the first shell.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let tree = try c.decode(TerminalSplitTree.self, forKey: .tree)
        let leaves = tree.leaves
        let first = leaves[0]
        let primary = (try? c.decodeIfPresent(TerminalShellID.self, forKey: .primary)).flatMap { leaves.contains($0) ? $0 : nil } ?? first
        let focused = (try? c.decodeIfPresent(TerminalShellID.self, forKey: .focused)).flatMap { leaves.contains($0) ? $0 : nil } ?? primary
        let folders = (try? c.decodeIfPresent([String: String].self, forKey: .folders)) ?? [:]
        self.init(tree: tree, focused: focused, primary: primary, folders: folders)
    }
}

extension TerminalSplit {
    /// A split as the session saved it, for the pane `paneID` that is being restored: every shell gets an id of its own again (the
    /// pane's id is new too) and the primary one is the pane's. `nil` = the pane has one shell: a saved tree that is damaged (a shell
    /// twice, more than `maxRestoredLeaves`) or is only the pane's shell.
    public static func restoring(_ saved: TerminalSplit, paneID: PaneID) -> TerminalSplit? {
        let leaves = saved.tree.leaves
        guard !leaves.isEmpty, leaves.count <= TerminalSplitLimits.maxRestoredLeaves, Set(leaves).count == leaves.count else { return nil }
        let primary = leaves.contains(saved.primary) ? saved.primary : leaves[0]
        var renamed: [TerminalShellID: TerminalShellID] = [primary: TerminalShellID(pane: paneID)]
        for id in leaves where renamed[id] == nil { renamed[id] = TerminalShellID() }
        func rename(_ tree: TerminalSplitTree) -> TerminalSplitTree {
            switch tree {
            case .leaf(let id): return .leaf(renamed[id] ?? id)
            case .split(let axis, let share, let first, let second):
                return .split(axis: axis, share: share, first: rename(first), second: rename(second))
            }
        }
        var folders: [String: String] = [:]
        for (old, folder) in saved.folders {
            if let new = renamed[TerminalShellID(old)], new != TerminalShellID(pane: paneID) { folders[new.raw] = folder }
        }
        let focused = renamed[saved.focused] ?? TerminalShellID(pane: paneID)
        let restored = TerminalSplit(
            tree: rename(saved.tree), focused: focused, primary: TerminalShellID(pane: paneID), folders: folders)
        return restored.isOneShell(of: paneID) ? nil : restored
    }

    /// Is this just the pane's own single shell (what `nil` says)?
    func isOneShell(of paneID: PaneID) -> Bool {
        if case .leaf(let id) = tree { return id == TerminalShellID(pane: paneID) }
        return false
    }
}
