import Foundation

/// The words of Get Info: the Size line, the header's second line, the dates, the several-items summary. Sizes and dates come from
/// the system's formatters (`ByteCountFormatter`, `Date.FormatStyle` via `Formatting`), so they follow the user's language and region
/// exactly like Finder's.
public enum GetInfoFormat {
    /// "1 byte", "28 bytes", "183,812 bytes" — digit grouping follows the user's region.
    public static func exactBytes(_ bytes: Int64) -> String {
        let number = bytes.formatted(.number)
        return bytes == 1 ? String(localized: "1 byte") : String(localized: "\(number) bytes")
    }

    /// "1 item", "3,412 items".
    public static func items(_ count: Int) -> String {
        count == 1 ? String(localized: "1 item") : String(localized: "\(count.formatted(.number)) items")
    }

    /// A short size: "Zero bytes", "28 bytes", "184 KB", "1.2 GB" (`ByteCountFormatter`, decimal units like Finder).
    public static func shortSize(_ bytes: Int64) -> String { Formatting.formatSize(bytes) }

    // MARK: size lines

    /// What the Size row says, in one or two lines.
    public struct SizeText: Sendable, Equatable {
        /// "184 KB (183,812 bytes)" · "1.2 GB on disk (3,412 items)" · "Calculating…".
        public var primary: String
        /// The smaller line under it: "192 KB on disk" for a file, "1,234,567,890 bytes" for a folder; `nil` when there is nothing more to say.
        public var secondary: String?

        public init(primary: String, secondary: String? = nil) {
            self.primary = primary
            self.secondary = secondary
        }
    }

    /// A file: its size and, below, what it takes on the disk. A small file says its bytes only ("28 bytes", "4 KB on disk").
    public static func fileSize(logical: Int64, allocated: Int64) -> SizeText {
        let primary: String
        if logical < 1000 {
            primary = logical == 0 ? String(localized: "Zero bytes") : exactBytes(logical)
        } else {
            primary = String(localized: "\(shortSize(logical)) (\(exactBytes(logical)))")
        }
        let onDisk: String? = allocated > 0 ? String(localized: "\(shortSize(allocated)) on disk") : nil
        return SizeText(primary: primary, secondary: onDisk)
    }

    /// A folder whose walk is done: "1.2 GB on disk (3,412 items)", and its bytes under it.
    public static func folderSize(_ totals: GetInfoFolderTotals) -> SizeText {
        let onDisk = totals.allocatedBytes == 0 ? String(localized: "Zero bytes") : shortSize(totals.allocatedBytes)
        var primary = String(localized: "\(onDisk) on disk (\(items(totals.items)))")
        if totals.isPartial { primary += " — " + String(localized: "some folders couldn’t be read") }
        return SizeText(primary: primary, secondary: totals.logicalBytes > 0 ? exactBytes(totals.logicalBytes) : nil)
    }

    /// A folder whose walk is running: "Calculating…" and how far it is ("1,204 items so far").
    public static func calculating(itemsSoFar: Int) -> SizeText {
        SizeText(primary: String(localized: "Calculating…"), secondary: itemsSoFar > 0 ? String(localized: "\(items(itemsSoFar)) so far") : nil)
    }

    // MARK: the header

    /// The header's second line: "PDF document — 184 KB". `size` is nil while a folder is still being counted.
    public static func headerKindAndSize(kind: String, size: String?) -> String {
        guard let size else { return kind }
        return String(localized: "\(kind) — \(size)")
    }

    /// The header's third line: "Modified: Today at 14:07".
    public static func headerModified(_ date: Date?, now: Date = Date()) -> String? {
        date.map { String(localized: "Modified: \(Formatting.formatDate($0, now: now))") }
    }

    /// A date row ("Today at 14:07"); "--" for a date the file system does not have (Finder's).
    public static func dateRow(_ date: Date?, now: Date = Date()) -> String {
        date.map { Formatting.formatDate($0, now: now) } ?? Formatting.folderSizePlaceholder
    }

    /// The window's title: "Report.pdf Info" (Finder's), or "3 Items Info" for the summary.
    public static func windowTitle(name: String) -> String { String(localized: "\(name) Info") }

    // MARK: several items

    /// "3 items" — the summary's name line.
    public static func summaryTitle(count: Int) -> String { items(count) }

    /// The kinds of a selection, most frequent first: "PNG image × 8, Folder × 3, PDF document"; more than `limit` kinds end with
    /// "+ 2 more". Equal counts keep the order the kinds were first seen in.
    public static func summarizeKinds(_ kinds: [String], limit: Int = 4) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for kind in kinds {
            if counts[kind] == nil { order.append(kind) }
            counts[kind, default: 0] += 1
        }
        let sorted = order.enumerated().sorted { a, b in
            let (ca, cb) = (counts[a.element] ?? 0, counts[b.element] ?? 0)
            return ca != cb ? ca > cb : a.offset < b.offset
        }.map(\.element)
        var parts = sorted.prefix(limit).map { kind -> String in
            let n = counts[kind] ?? 1
            return n > 1 ? "\(kind) × \(n)" : kind
        }
        if sorted.count > limit { parts.append(String(localized: "+ \(sorted.count - limit) more")) }
        return parts.joined(separator: ", ")
    }

    /// The folder every item lives in, or `nil` when they live in several (the summary's "Where").
    public static func commonParent(of urls: [URL]) -> URL? {
        guard let first = urls.first?.parentFolder else { return nil }
        return urls.allSatisfy { $0.parentFolder == first } ? first : nil
    }

    // MARK: places

    /// The path as a person reads it: the home folder is `~`.
    public static func displayPath(_ url: URL, home: URL) -> String {
        let path = PathUtil.normalize(url.path)
        let homePath = PathUtil.normalize(home.path)
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }
}
