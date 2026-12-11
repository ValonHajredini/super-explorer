import Foundation

// The pure rules of FS1 (folder sizes): what a folder's size says, which folder the disk card follows, the card's bar, and how often a
// list that is sorted by Size may re-sort while answers come in. Nothing here touches the disk or a window.

/// What the Size column, the disk card and the preview say about one folder.
public enum FolderSizeText {
    /// The Size cell of a folder row while View ▸ Show Folder Sizes is on: "Calculating…" until the walk has an answer, then the size
    /// (Finder's wording, `Formatting.formatSize`); `--` for a folder nobody may open.
    public static func listCell(_ result: FolderSizeResult?) -> String {
        guard let result else { return calculating }
        return result.isUnreadable ? Formatting.folderSizePlaceholder : Formatting.formatSize(result.bytes)
    }

    public static var calculating: String { String(localized: "Calculating…") }

    /// "Calculating…" with what the walk has found so far ("Calculating… 1.2 GB"), as the disk card shows it.
    public static func calculating(soFar bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return calculating }
        return String(localized: "Calculating… \(Formatting.formatSize(bytes))")
    }

    /// The preview pane's "Size" row of a folder (P1's seam): "Calculating…" with what the walk has found so far, then the size. `nil` =
    /// nothing to say — the pane keeps its own `--`: a folder nobody may open, and a volume's root nobody asked to measure (`isManualOnly`).
    public static func previewRow(_ result: FolderSizeResult?, isManualOnly: Bool, soFar bytes: Int64?) -> String? {
        if let result { return result.isUnreadable ? nil : Formatting.formatSize(result.bytes) }
        return isManualOnly ? nil : calculating(soFar: bytes)
    }

    /// The tooltip of a measured size: how many items it counts and whether some folders could not be read.
    public static func detail(_ result: FolderSizeResult) -> String {
        let count = String(localized: "\(result.totals.items.formatted()) items in all subfolders")
        guard result.totals.isPartial else { return count }
        return count + " · " + String(localized: "some folders couldn’t be read")
    }
}

public enum FolderSizePolicy {
    /// At most this many selected folders are measured on the selection's behalf (the status bar asks for at most as many).
    public static let selectionLimit = 200

    /// A volume's root is too big to measure on its own initiative (minutes of disk work, rarely wanted): the card says `—` and offers
    /// "Calculate", the status bar leaves the folder out of its total. `mounts` are the mount points of the volumes (`/` is one).
    public static func isManualOnly(_ folder: URL, mounts: [String]) -> Bool {
        let path = PathUtil.normalize(folder.path)
        if path == "/" { return true }
        if path.hasPrefix("/Volumes/"), path.split(separator: "/").count == 2 { return true }
        return mounts.contains { PathUtil.normalize($0) == path }
    }

    /// The folder the disk card names: the one folder the pane has selected, else the pane's own folder.
    public struct Target: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case selected, current }
        public var url: URL
        public var kind: Kind
        public init(url: URL, kind: Kind) {
            self.url = url
            self.kind = kind
        }
    }

    /// - Parameters:
    ///   - selectedEntry: the entry of the pane's selection when exactly one item is selected (the caller looks it up), else `nil`.
    public static func target(paneFolder: URL, selectedEntry: FileEntry?) -> Target {
        if let entry = selectedEntry, entry.isDirectoryOnDisk { return Target(url: entry.url, kind: .selected) }
        return Target(url: paneFolder, kind: .current)
    }

    /// The folders a window wants measured for its selection: the selected folders (the first `selectionLimit`, in the order the pane
    /// lists them) and the card's target, which comes first. Folders that are manual-only are left out.
    public static func selectionDemand(target: URL, selectedFolders: [URL], mounts: [String]) -> [URL] {
        var seen = Set<URL>()
        var out: [URL] = []
        for url in [target] + selectedFolders.prefix(selectionLimit) where seen.insert(url).inserted {
            if !isManualOnly(url, mounts: mounts) { out.append(url) }
        }
        return out
    }

    /// While a list is sorted by Size and answers keep coming, it re-sorts at most this often (~10 ms of sorting per 1,000 entries): the
    /// rows move in steps, not once per folder.
    public static func sortInterval(forCount count: Int) -> TimeInterval {
        min(4.0, max(0.4, Double(count) / 40_000.0))
    }
}

/// The disk card's usage bar with the folder called out: a dark "used" part and, as the tail of it, a light part for the folder.
public enum DiskBar {
    /// Below this share of the volume the folder is not drawn ("Too small to show in the bar"): 0.05 % of a 1 TB disk is 500 MB.
    public static let tooSmallFraction = 0.0005
    /// A drawn folder is never thinner than this share of the bar (about 4 pt of the card's ~320 pt bar), so 3.2 GB on a 1 TB disk
    /// (0.32 %) is still a slice the eye finds. It is widened out of the used space, never added to it.
    public static let minimumVisibleFraction = 0.012

    public struct Segments: Sendable, Equatable {
        /// The dark part: used space without the folder's slice (0…1 of the bar).
        public var used: Double
        /// The light part: the folder's slice, taken out of the used space (0…1 of the bar).
        public var highlight: Double
        /// There is a folder, but it is smaller than `tooSmallFraction` of the volume, so it is not drawn.
        public var highlightTooSmall: Bool
        /// Everything used, folder included (0…1).
        public var usedTotal: Double { used + highlight }

        public init(used: Double, highlight: Double, highlightTooSmall: Bool) {
            self.used = used
            self.highlight = highlight
            self.highlightTooSmall = highlightTooSmall
        }
    }

    /// The folder is part of the used space, so its slice replaces the tail of the dark part instead of adding to it.
    public static func segments(total: Int64, used: Int64, highlight: Int64?) -> Segments {
        guard total > 0 else { return Segments(used: 0, highlight: 0, highlightTooSmall: false) }
        let usedFraction = Double(min(max(used, 0), total)) / Double(total)
        guard let highlight else { return Segments(used: usedFraction, highlight: 0, highlightTooSmall: false) }
        let share = Double(min(max(highlight, 0), min(max(used, 0), total))) / Double(total)
        if share < tooSmallFraction { return Segments(used: usedFraction, highlight: 0, highlightTooSmall: true) }
        // widened to the visible minimum, but never beyond the used space it is a part of
        let slice = min(max(share, minimumVisibleFraction), usedFraction)
        return Segments(used: usedFraction - slice, highlight: slice, highlightTooSmall: false)
    }

    /// The line under the folder row: "Light blue in the bar = Documents", or why there is no slice.
    public static func legend(name: String, tooSmall: Bool) -> String {
        tooSmall ? String(localized: "Too small to show in the bar") : String(localized: "Light blue in the bar = \(name)")
    }

    /// "Selected folder" / "This folder": what the card calls the folder it shows.
    public static func kicker(_ kind: FolderSizePolicy.Target.Kind) -> String {
        kind == .selected ? String(localized: "Selected folder") : String(localized: "This folder")
    }
}
