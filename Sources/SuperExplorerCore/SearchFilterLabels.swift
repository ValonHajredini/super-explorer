import Foundation

/// The words of S2: the filter rows, the count line's filter list, the contents wording. Sizes come from the system's formatter
/// (the unit names are the Size column's), dates from `Date.FormatStyle`.
extension SearchLabels {
    // MARK: match

    public static func matchTitle(_ match: SearchMatch) -> String {
        switch match {
        case .name: String(localized: "Name")
        case .nameAndContents: String(localized: "Name and contents")
        }
    }

    // MARK: filter rows

    public static func attributeTitle(_ attribute: SearchFilterAttribute) -> String {
        switch attribute {
        case .kind: String(localized: "Kind")
        case .modified: String(localized: "Date Modified")
        case .size: String(localized: "Size")
        }
    }

    /// A Kind pop-up item: "Image".
    public static func kindTitle(_ kind: SearchKind) -> String {
        switch kind {
        case .folder: String(localized: "Folder")
        case .image: String(localized: "Image")
        case .pdf: String(localized: "PDF")
        case .document: String(localized: "Document")
        case .code: String(localized: "Code")
        case .archive: String(localized: "Archive")
        case .audio: String(localized: "Audio")
        case .video: String(localized: "Video")
        }
    }

    /// The same kind in the count line: "Images".
    public static func kindPlural(_ kind: SearchKind) -> String {
        switch kind {
        case .folder: String(localized: "Folders")
        case .image: String(localized: "Images")
        case .pdf: String(localized: "PDFs")
        case .document: String(localized: "Documents")
        case .code: String(localized: "Code")
        case .archive: String(localized: "Archives")
        case .audio: String(localized: "Audio")
        case .video: String(localized: "Videos")
        }
    }

    /// The date pop-up's items: "Last 7 days".
    public static func dateTitle(_ range: SearchDateRange) -> String {
        switch range {
        case .today: String(localized: "Today")
        case .last7Days: String(localized: "Last 7 days")
        case .last30Days: String(localized: "Last 30 days")
        case .thisYear: String(localized: "This year")
        case .custom: String(localized: "Custom")
        }
    }

    public static func comparisonTitle(_ comparison: SizeComparison) -> String {
        switch comparison {
        case .largerThan: String(localized: "is larger than")
        case .smallerThan: String(localized: "is smaller than")
        }
    }

    // MARK: the count line

    /// "Images", "last 7 days", "larger than 10 MB" — one filter as the count line says it.
    public static func filterPhrase(_ filter: SearchFilter, locale: Locale = .current) -> String {
        switch filter {
        case .kind(let kind):
            return kindPlural(kind)
        case .modified(let range):
            switch range {
            case .today: return String(localized: "today")
            case .last7Days: return String(localized: "last 7 days")
            case .last30Days: return String(localized: "last 30 days")
            case .thisYear: return String(localized: "this year")
            case .custom(let a, let b):
                let from = min(a, b), to = max(a, b)
                let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
                return Calendar.current.isDate(from, inSameDayAs: to)
                    ? from.formatted(style) : String(localized: "\(from.formatted(style)) – \(to.formatted(style))")
            }
        case .size(let comparison, let value, let unit):
            // the amount as the user set it ("2.5 KB"), not rounded the way the Size column rounds a file
            let amount = "\(value.formatted(.number.precision(.fractionLength(0...2)).locale(locale))) \(unit.symbol)"
            switch comparison {
            case .largerThan: return String(localized: "larger than \(amount)")
            case .smallerThan: return String(localized: "smaller than \(amount)")
            }
        }
    }

    /// "Images · last 7 days" (empty without filters).
    public static func filterSummary(_ filters: [SearchFilter], locale: Locale = .current) -> String {
        filters.map { filterPhrase($0, locale: locale) }.joined(separator: " · ")
    }

    /// The count line with the filters after it: "12 results in Downloads + subfolders · Images · last 7 days".
    public static func header(
        total: Int, truncated: Bool, rootName: String, scope: SearchScope, filters: [SearchFilter], locale: Locale = .current
    ) -> String {
        let base = header(total: total, truncated: truncated, rootName: rootName, scope: scope, locale: locale)
        guard !filters.isEmpty else { return base }
        return String(localized: "\(base) · \(filterSummary(filters, locale: locale))")
    }

    // MARK: nothing found, and what was not read

    /// "Nothing in Downloads or its subfolders has “auth” in its name or contents." (+ "Try removing a filter." while filters narrow it)
    public static func nothingFound(query: String, rootName: String, scope: SearchScope, match: SearchMatch, filters: [SearchFilter]) -> String {
        guard match == .nameAndContents || !filters.isEmpty else { return nothingFound(query: query, rootName: rootName, scope: scope) }
        let what = match == .nameAndContents ? String(localized: "name or contents") : String(localized: "name")
        let sentence: String
        switch scope {
        case .subfolders: sentence = String(localized: "Nothing in \(rootName) or its subfolders has “\(query)” in its \(what).")
        case .folder: sentence = String(localized: "Nothing in \(rootName) has “\(query)” in its \(what).")
        case .mac: sentence = String(localized: "Spotlight found nothing with “\(query)” in its \(what).")
        }
        return filters.isEmpty ? sentence : sentence + " " + String(localized: "Try removing a filter.")
    }

    /// The footnote of a contents search that did not read everything; `nil` when it did.
    public static func contentsNote(tooLarge: Int, limited: Bool, options: ContentSearchOptions = ContentSearchOptions(), locale: Locale = .current) -> String? {
        var parts: [String] = []
        if tooLarge > 0 {
            let limit = byteText(options.maxFileBytes, locale: locale)
            parts.append(
                tooLarge == 1
                    ? String(localized: "1 file over \(limit) was not searched inside.")
                    : String(localized: "\(tooLarge.formatted(.number.locale(locale))) files over \(limit) were not searched inside."))
        }
        if limited {
            parts.append(String(localized: "Searching inside files stopped after \(byteText(options.budgetBytes, locale: locale)); the rest were matched by name only."))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func byteText(_ bytes: Int64, locale: Locale = .current) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        formatter.includesActualByteCount = false
        return formatter.string(fromByteCount: bytes)
    }
}

extension SearchLabels {
    /// The tooltip of a hit found by its text: "3 matches, the first on line 12".
    public static func matchSummary(count: Int, line: Int, locale: Locale = .current) -> String {
        let number = count.formatted(.number.locale(locale)), lineNumber = line.formatted(.number.locale(locale))
        return count == 1 ? String(localized: "1 match, on line \(lineNumber)") : String(localized: "\(number) matches, the first on line \(lineNumber)")
    }
}
