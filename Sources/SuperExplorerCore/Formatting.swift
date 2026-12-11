import Foundation

/// Size, date and count wording shared by every view. Numbers, units, months and the 12/24-hour clock come from the SYSTEM's
/// formatters (`ByteCountFormatStyle`, `Date.FormatStyle`) so they follow the user's language and region exactly like Finder's;
/// the few phrases of our own ("Today at …", "3 selected") go through `String(localized:)`.
public enum Formatting {
    /// What the Size column shows for a folder or a package: Finder's two hyphens.
    public static var folderSizePlaceholder: String { String(localized: "--") }

    /// Finder-style decimal sizes ("532 bytes", "184 KB", "3.2 GB") from the system's `ByteCountFormatter` (the unit names and
    /// the decimal separator follow the user's region). `--` for a negative value; Finder's "Zero bytes" for an empty file.
    public static func formatSize(_ bytes: Int64) -> String {
        if bytes < 0 { return folderSizePlaceholder }
        if bytes == 0 { return String(localized: "Zero bytes") }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        formatter.includesActualByteCount = false
        return formatter.string(fromByteCount: bytes)
    }

    /// "Today at 02:41" · "Yesterday at 23:10" · "2 Dec 2026 at 08:00" (Finder's Date Modified wording; the time uses the
    /// user's 12/24-hour setting, the date their region's format).
    public static func formatDate(
        _ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today at \(time)") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Yesterday at \(time)")
        }
        let day = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        return String(localized: "\(day) at \(time)")
    }

    /// The Size cell: the placeholder for a folder or a package, the byte size for a file.
    public static func sizeText(for entry: FileEntry) -> String {
        if entry.isDirectoryOnDisk { return folderSizePlaceholder }
        guard let size = entry.size else { return folderSizePlaceholder }
        return formatSize(size)
    }

    /// The Date Modified cell ("" when the system did not say).
    public static func dateText(for entry: FileEntry, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let d = entry.modified else { return "" }
        return formatDate(d, now: now, calendar: calendar)
    }

    /// "0 items" · "1 item" · "12 items" — the status bar.
    public static func itemCount(_ n: Int) -> String { n == 1 ? String(localized: "1 item") : String(localized: "\(n) items") }

    /// "3 selected".
    public static func selectedCount(_ n: Int) -> String { String(localized: "\(n) selected") }
}
