import Foundation

/// The pure rules of the column view (Finder's, and Hap's E3.2): which folders the columns show, what each column has
/// selected, and which pane state a set of columns stands for. The AppKit side (an `NSBrowser`) only draws a plan and
/// reports the plan it is showing; every decision is made here, where it is unit-tested.
public enum ColumnLayout {
    /// The folder the first column shows. The root a pane already has stays while `path` is that folder or lies below it;
    /// anything else (a sidebar click, Back past the root, ← at the first column) starts over from `path`.
    public static func root(keeping current: URL?, for path: URL) -> URL {
        let path = path.fileNormalized
        guard let current = current?.fileNormalized else { return path }
        return path == current || PathUtil.isInside(path, of: current) ? current : path
    }

    /// The folders of the columns, left to right: `root`, then every folder on the way down to `path`. A `path` outside
    /// `root` yields just `[path]` (the caller starts over from it).
    public static func folders(root: URL, path: URL) -> [URL] {
        let root = root.fileNormalized
        let path = path.fileNormalized
        guard path == root || PathUtil.isInside(path, of: root) else { return [path] }
        let below = path.pathComponents.dropFirst(root.pathComponents.count)
        var folders = [root]
        var current = root
        for part in below {
            current = current.appendingPathComponent(part, isDirectory: false).fileNormalized
            folders.append(current)
        }
        return folders
    }
}

/// What a column browser shows: one entry per column, each with the folder it lists and the items selected in it.
/// A model plan ("what the pane says") and a browser plan ("what the browser shows") are compared with `matches`.
public struct ColumnPlan: Equatable, Sendable {
    public struct Column: Equatable, Sendable {
        public var folder: URL
        public var selected: [URL]

        public init(folder: URL, selected: [URL] = []) {
            self.folder = folder.fileNormalized
            self.selected = selected.map(\.fileNormalized)
        }
    }

    public var columns: [Column]

    public init(columns: [Column]) { self.columns = columns }

    /// The plan for a pane: the chain of folders from `root` to `path`, each selecting the next folder on the way; the last
    /// column selects what the pane selects. One selected folder is shown (its contents are one more column, with nothing
    /// selected); one selected file is shown by the preview, which is not a column.
    public static func make(root: URL, path: URL, selection: [URL], selectionIsFolder: Bool) -> ColumnPlan {
        let chain = ColumnLayout.folders(root: root, path: path)
        var columns = chain.enumerated().map { index, folder in
            Column(folder: folder, selected: index + 1 < chain.count ? [chain[index + 1]] : selection)
        }
        if selection.count == 1, selectionIsFolder, let only = selection.first { columns.append(Column(folder: only)) }
        return ColumnPlan(columns: columns)
    }

    /// The pane state this plan stands for: the folder of the deepest column that has a selection, with that selection.
    /// Nothing selected anywhere = the last column's folder.
    public var paneTarget: (path: URL, selection: [URL]) {
        if let column = columns.last(where: { !$0.selected.isEmpty }) { return (column.folder, column.selected) }
        return (columns.last?.folder ?? URL(fileURLWithPath: "/"), [])
    }

    /// Same folders, same selections (order of the selected items does not matter).
    public func matches(_ other: ColumnPlan) -> Bool {
        columns.count == other.columns.count
            && zip(columns, other.columns).allSatisfy { $0.folder == $1.folder && Set($0.selected) == Set($1.selected) }
    }

    /// How many leading columns list the same folder as `other`'s (they can stay as they are).
    public func commonPrefix(with other: ColumnPlan) -> Int {
        var n = 0
        while n < columns.count, n < other.columns.count, columns[n].folder == other.columns[n].folder { n += 1 }
        return n
    }
}

/// Column widths by depth (Finder keeps one width per level, not per folder). Pure and `Codable`: the app stores it under
/// the `column-view` settings namespace.
public struct ColumnWidths: Codable, Equatable, Sendable {
    public static let standard: Double = 220
    public static let minimum: Double = 120
    public static let maximum: Double = 600

    /// The width of the column at depth 0, 1, 2…; a depth nobody has resized yet uses the last width known.
    public private(set) var widths: [Double]

    public init(widths: [Double] = []) { self.widths = widths.map(Self.clamp) }

    public static func clamp(_ width: Double) -> Double { min(maximum, max(minimum, width.isFinite ? width : standard)) }

    public func width(at depth: Int) -> Double {
        guard depth >= 0 else { return Self.standard }
        if depth < widths.count { return widths[depth] }
        return widths.last ?? Self.standard
    }

    /// Remember what the browser shows now: its columns' widths, in order. Depths deeper than the browser has keep
    /// their old width (the user resized them in an earlier, deeper visit).
    public mutating func record(_ shown: [Double]) {
        for (depth, width) in shown.enumerated() {
            if depth < widths.count { widths[depth] = Self.clamp(width) } else { widths.append(Self.clamp(width)) }
        }
    }
}
