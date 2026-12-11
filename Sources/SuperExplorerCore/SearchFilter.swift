import Foundation
import UniformTypeIdentifiers

// Search filters (S2, Hap's E5.3 Kind / Modified, plus Size): the criteria a search result must also meet. Pure and Foundation-only —
// the scope bar's rows only build these values, the walk applies them while hits stream in (so the "first 5,000" cap counts what
// the user would see), and the count line words them. Filters combine with AND.

// MARK: kind

/// The Kind families the filter offers (Finder's Kind menu, trimmed to the families this app already tells apart).
public enum SearchKind: String, Sendable, Codable, CaseIterable, Hashable {
    case folder, image, pdf, document, code, archive, audio, video

    /// Lower-case extensions of each family (no dot). The same table answers "is this one of those?" for the walk's cheap
    /// pre-check and for the final test, so the two can never disagree about a known extension.
    static let extensions: [SearchKind: Set<String>] = [
        .image: [
            "jpg", "jpeg", "jfif", "png", "gif", "webp", "svg", "heic", "heif", "avif", "tiff", "tif", "bmp", "ico", "icns", "raw", "psd",
            "cr2", "nef", "arw", "dng",
        ],
        .pdf: ["pdf"],
        .document: [
            "txt", "text", "md", "markdown", "rtf", "log", "doc", "docx", "pages", "odt", "ppt", "pptx", "key", "odp", "xls", "xlsx",
            "numbers", "ods", "csv", "tsv", "epub",
        ],
        .code: [
            "ts", "tsx", "js", "jsx", "mjs", "cjs", "json", "html", "htm", "css", "scss", "sass", "less", "xml", "yml", "yaml", "toml",
            "sql", "py", "rb", "go", "rs", "swift", "java", "kt", "kts", "c", "h", "cc", "cpp", "cxx", "hpp", "m", "mm", "cs", "dart",
            "php", "lua", "vue", "svelte", "sh", "zsh", "bash", "fish", "pl", "r", "scala", "ex", "exs", "hs", "clj", "ini", "gradle",
        ],
        .archive: ["zip", "tar", "gz", "tgz", "bz2", "xz", "zst", "rar", "7z", "dmg", "iso", "pkg", "jar"],
        .audio: ["mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "aif", "aiff", "aifc", "caf", "wma", "mid", "midi"],
        .video: ["mp4", "m4v", "mov", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "3gp"],
    ]

    private static let byExtension: [String: SearchKind] = {
        var table: [String: SearchKind] = [:]
        for (kind, set) in extensions { for ext in set { table[ext] = kind } }
        return table
    }()

    /// The family of a file by its extension, `nil` when the table does not know it.
    public static func family(ofExtension ext: String) -> SearchKind? { byExtension[ext] }

    /// The family of an entry: a folder, else its extension's family, else what its type (UTI) conforms to; `nil` = none of them
    /// (an application, a `.xcodeproj`, a file with an unknown extension).
    public static func family(of entry: FileEntry) -> SearchKind? {
        if entry.isDirectory { return .folder }
        if entry.isPackage {
            return family(ofExtension: entry.ext)
        }
        if let known = family(ofExtension: entry.ext) { return known }
        if let id = entry.contentTypeIdentifier, let type = UTType(id) { return family(of: type) }
        return nil
    }

    /// The system's own answer for a type the table does not list (`.jfif`-like extensions, `public.avif`…).
    static func family(of type: UTType) -> SearchKind? {
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .sourceCode) { return .code }
        if type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) || type.conforms(to: .text) { return .document }
        return nil
    }

    public func matches(_ entry: FileEntry) -> Bool { Self.family(of: entry) == self }
}

// MARK: date

/// The "Date Modified" choices. Today is since this morning, the two "last N days" are rolling (now minus N × 24 h — Hap's rule),
/// this year is since 1 January, local time; a custom range is whole days, both ends included.
public enum SearchDateRange: Sendable, Equatable, Hashable {
    case today, last7Days, last30Days, thisYear
    case custom(from: Date, to: Date)

    /// `[from, to)` — either end `nil` is open. A custom range whose ends are the wrong way round is read the right way round.
    public func bounds(now: Date, calendar: Calendar = .current) -> (from: Date?, to: Date?) {
        switch self {
        case .today: return (calendar.startOfDay(for: now), nil)
        case .last7Days: return (now.addingTimeInterval(-7 * 86_400), nil)
        case .last30Days: return (now.addingTimeInterval(-30 * 86_400), nil)
        case .thisYear:
            let year = calendar.component(.year, from: now)
            return (calendar.date(from: DateComponents(year: year, month: 1, day: 1)), nil)
        case .custom(let a, let b):
            let first = min(a, b), last = max(a, b)
            let start = calendar.startOfDay(for: first)
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last))
            return (start, end)
        }
    }

    public func contains(_ date: Date, now: Date, calendar: Calendar = .current) -> Bool {
        let (from, to) = bounds(now: now, calendar: calendar)
        if let from, date < from { return false }
        if let to, date >= to { return false }
        return true
    }
}

// MARK: size

public enum SizeComparison: String, Sendable, Codable, CaseIterable, Hashable {
    case largerThan, smallerThan
}

/// Decimal units, the ones the Size column shows (`ByteCountFormatter` file style: 1 KB = 1,000 bytes).
public enum SizeUnit: String, Sendable, Codable, CaseIterable, Hashable {
    case kilobytes, megabytes, gigabytes

    public var bytes: Double {
        switch self {
        case .kilobytes: 1_000
        case .megabytes: 1_000_000
        case .gigabytes: 1_000_000_000
        }
    }

    public var symbol: String {
        switch self {
        case .kilobytes: "KB"
        case .megabytes: "MB"
        case .gigabytes: "GB"
        }
    }
}

// MARK: the filter

/// What a filter row is about (the row's first pop-up).
public enum SearchFilterAttribute: String, Sendable, Codable, CaseIterable, Hashable {
    case kind, modified, size
}

public enum SearchFilter: Sendable, Equatable, Hashable {
    case kind(SearchKind)
    case modified(SearchDateRange)
    case size(SizeComparison, amount: Double, unit: SizeUnit)

    public var attribute: SearchFilterAttribute {
        switch self {
        case .kind: .kind
        case .modified: .modified
        case .size: .size
        }
    }

    /// The bytes of a size filter's amount.
    public var sizeBytes: Int64? {
        guard case .size(_, let amount, let unit) = self else { return nil }
        let value = amount * unit.bytes
        guard value.isFinite else { return nil }
        return Int64(max(0, min(value, Double(Int64.max / 2))).rounded())
    }

    /// The row a fresh "Add Filter" starts with: Kind is Image, modified in the last 7 days, larger than 1 MB.
    public static func starter(for attribute: SearchFilterAttribute) -> SearchFilter {
        switch attribute {
        case .kind: .kind(.image)
        case .modified: .modified(.last7Days)
        case .size: .size(.largerThan, amount: 1, unit: .megabytes)
        }
    }
}

// MARK: applying them

/// A list of filters ready to test entries (the clock read once, so a long walk judges every entry against the same "now").
public struct SearchFilterSet: Sendable {
    public let filters: [SearchFilter]
    private let now: Date
    private let calendar: Calendar

    public init(_ filters: [SearchFilter], now: Date = Date(), calendar: Calendar = .current) {
        self.filters = filters
        self.now = now
        self.calendar = calendar
    }

    public var isEmpty: Bool { filters.isEmpty }

    /// Does the entry pass EVERY filter? A folder passes Kind "Folder" and a date range, never a Size (it has none); a file never
    /// passes Kind "Folder".
    public func accepts(_ entry: FileEntry) -> Bool {
        for filter in filters {
            switch filter {
            case .kind(let kind):
                if !kind.matches(entry) { return false }
            case .modified(let range):
                guard let modified = entry.modified, range.contains(modified, now: now, calendar: calendar) else { return false }
            case .size(let comparison, _, _):
                guard let size = entry.size, let limit = filter.sizeBytes else { return false }
                if !Self.passes(size, comparison, limit) { return false }
            }
        }
        return true
    }

    /// Cheap early "no" from a file's extension alone, for the content walk (so it never opens a file the Kind filter will refuse).
    /// Only says yes when `accepts` is sure to refuse it: an extension the table does not know is never rejected here.
    public func rejects(fileExtension ext: String) -> Bool {
        for case .kind(let kind) in filters {
            if kind == .folder { return true }  // a regular file is never a folder
            if let family = SearchKind.family(ofExtension: ext), family != kind { return true }
        }
        return false
    }

    /// The same for a file's size and modification time (one `lstat`), before it is opened.
    public func rejects(size: Int64, modified: Date) -> Bool {
        for filter in filters {
            switch filter {
            case .modified(let range):
                if !range.contains(modified, now: now, calendar: calendar) { return true }
            case .size(let comparison, _, _):
                guard let limit = filter.sizeBytes else { return true }
                if !Self.passes(size, comparison, limit) { return true }
            case .kind: break
            }
        }
        return false
    }

    private static func passes(_ size: Int64, _ comparison: SizeComparison, _ limit: Int64) -> Bool {
        switch comparison {
        case .largerThan: size > limit
        case .smallerThan: size < limit
        }
    }
}

// MARK: rows of filters

public enum SearchFilters {
    /// The amount of a Size row as the user typed it: "2.5" and "2,5" both mean two and a half (either separator, whatever the
    /// region); "1,000,000" and "1.000,5" read the separators that come more than once, or before the last other one, as grouping.
    /// A negative number, a number too big to be a size, or anything that is not a number is `nil`.
    public static func parseAmount(_ text: String) -> Double? {
        var t = text.filter { !$0.isWhitespace && $0 != "\u{202F}" && $0 != "\u{00A0}" && $0 != "'" && $0 != "’" }
        guard !t.isEmpty, t.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == ",") }) else { return nil }
        let commas = t.filter { $0 == "," }.count, dots = t.filter { $0 == "." }.count
        if commas > 0 && dots > 0 {
            // both kinds: the one that comes last is the decimal separator, the other groups thousands
            let decimal: Character = (t.lastIndex(of: ",") ?? t.startIndex) > (t.lastIndex(of: ".") ?? t.startIndex) ? "," : "."
            let grouping: Character = decimal == "," ? "." : ","
            t = t.filter { $0 != grouping }
            if t.filter({ $0 == decimal }).count > 1 { return nil }
            t = t.replacingOccurrences(of: String(decimal), with: ".")
        } else if commas + dots > 1 {
            t = t.filter { $0 != "," && $0 != "." }  // "1,000,000": only grouping
        } else {
            t = t.replacingOccurrences(of: ",", with: ".")
        }
        guard let value = Double(t), value.isFinite, value >= 0, value <= 1_000_000 else { return nil }
        return value
    }

    /// At most one filter per attribute: two Kind rows ("Image" and "PDF") could never both hold, and a second Size or date row
    /// would be a range the rows do not offer. The first one of an attribute wins.
    public static func normalized(_ filters: [SearchFilter]) -> [SearchFilter] {
        var seen: Set<SearchFilterAttribute> = []
        return filters.filter { seen.insert($0.attribute).inserted }
    }

    /// The attribute "Add Filter" adds next (the first one no row has yet), `nil` when every attribute has its row.
    public static func nextAttribute(after filters: [SearchFilter]) -> SearchFilterAttribute? {
        let used = Set(filters.map(\.attribute))
        return SearchFilterAttribute.allCases.first { !used.contains($0) }
    }

    /// `filter` as the row for `attribute` (a row whose first pop-up changed): the same position, a fresh starter of the new kind.
    /// Choosing an attribute another row already has changes nothing.
    public static func changing(_ filters: [SearchFilter], at index: Int, to attribute: SearchFilterAttribute) -> [SearchFilter] {
        guard filters.indices.contains(index), filters[index].attribute != attribute else { return filters }
        guard !filters.contains(where: { $0.attribute == attribute }) else { return filters }
        var out = filters
        out[index] = .starter(for: attribute)
        return out
    }
}
