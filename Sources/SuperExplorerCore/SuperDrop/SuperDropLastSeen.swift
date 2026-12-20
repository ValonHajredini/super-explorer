import Foundation

/// NB10 (rule book §17.5): how long ago a computer that went quiet was seen, in the system's own words ("2 hours ago", "yesterday").
public enum SuperDropLastSeen {
    /// "Last seen 2 hours ago". `now` is handed in so a test (and the map's minute tick) decides what the time is.
    public static func text(since seen: Date, now: Date, locale: Locale = .current) -> String {
        String(localized: "Last seen \(relative(since: seen, now: now, locale: locale))")
    }

    /// Just the relative part, "2 hours ago". Less than a minute reads "now" in the system's words.
    public static func relative(since seen: Date, now: Date, locale: Locale = .current) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: min(seen, now), relativeTo: now)
    }
}
