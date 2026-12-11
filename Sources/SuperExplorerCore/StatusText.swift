import Foundation

/// The status bar's wording, long and short (the short forms are what a narrow window shows, `StatusFit` decides when).
/// Numbers and units come from the system's formatters, so they follow the user's region like Finder's.
public enum StatusText {
    /// "7 items" · "7 items, 3 groups" · short: "7 items" (the groups part is the long wording's).
    /// `groups` is the seam G1 fills in: 0 says nothing.
    public static func items(_ count: Int, groups: Int = 0, short: Bool = false) -> String {
        let items = Formatting.itemCount(count)
        guard groups > 0, !short else { return items }
        let groupsText = groups == 1 ? String(localized: "1 group") : String(localized: "\(groups) groups")
        return String(localized: "\(items), \(groupsText)")
    }

    /// "3 selected" · short: "3 sel."
    public static func selected(_ count: Int, short: Bool = false) -> String {
        short ? String(localized: "\(count) sel.") : Formatting.selectedCount(count)
    }

    /// The selection's size in brackets — "(3.2 GB)", "(—)" for folders nobody has measured yet — or nil when there is
    /// nothing to say (nothing is selected, or the sizes are still being added up).
    public static func selectionSize(_ summary: SelectionSummary?) -> String? {
        guard let summary, summary.files + summary.folders > 0 else { return nil }
        guard summary.hasKnownSize else { return String(localized: "(—)") }
        return String(localized: "(\(Formatting.formatSize(summary.totalBytes)))")
    }

    /// What a screen reader says for the size: "3.2 GB", or why there is none.
    public static func selectionSizeSpoken(_ summary: SelectionSummary?) -> String? {
        guard let summary, summary.files + summary.folders > 0 else { return nil }
        guard summary.hasKnownSize else { return String(localized: "Folder sizes are not counted") }
        let size = Formatting.formatSize(summary.totalBytes)
        return summary.isComplete ? size : String(localized: "\(size), folders still being measured are not counted")
    }

    /// The disk text: "Macintosh HD · 412 GB of 994 GB free", short "412 GB free". Whole gigabytes from 1 GB up, like the disk
    /// card's caption (`DiskUsage.size`); nil until both numbers are known.
    public static func volume(name: String, available: Int64?, total: Int64?, short: Bool = false) -> String? {
        guard let available, let total, total > 0 else { return nil }
        let free = DiskUsage.size(min(max(0, available), total))
        if short { return String(localized: "\(free) free") }
        return String(localized: "\(name) · \(free) of \(DiskUsage.size(total)) free")
    }
}
