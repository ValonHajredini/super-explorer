using System.Globalization;

namespace SuperExplorer.Core;

/// <summary>The words of the filter rows, the status line's filter list and the contents wording. Pure, so they are tested.</summary>
public static class SearchFilterLabels
{
    public static string MatchTitle(SearchMatch match) => match == SearchMatch.Name ? "Name" : "Name and contents";

    public static string AttributeTitle(SearchFilterAttribute attribute) => attribute switch
    {
        SearchFilterAttribute.Kind => "Kind",
        SearchFilterAttribute.Modified => "Date modified",
        _ => "Size",
    };

    /// <summary>A Kind pop-up item: "Image".</summary>
    public static string KindTitle(SearchKind kind) => kind switch
    {
        SearchKind.Folder => "Folder", SearchKind.Image => "Image", SearchKind.Pdf => "PDF", SearchKind.Document => "Document",
        SearchKind.Code => "Code", SearchKind.Archive => "Archive", SearchKind.Audio => "Audio", _ => "Video",
    };

    /// <summary>The same kind in the status line: "Images".</summary>
    public static string KindPlural(SearchKind kind) => kind switch
    {
        SearchKind.Folder => "Folders", SearchKind.Image => "Images", SearchKind.Pdf => "PDFs", SearchKind.Document => "Documents",
        SearchKind.Code => "Code", SearchKind.Archive => "Archives", SearchKind.Audio => "Audio", _ => "Videos",
    };

    /// <summary>The date pop-up's items: "Last 7 days".</summary>
    public static string DateTitle(DateRangeKind kind) => kind switch
    {
        DateRangeKind.Today => "Today", DateRangeKind.Last7Days => "Last 7 days", DateRangeKind.Last30Days => "Last 30 days",
        DateRangeKind.ThisYear => "This year", _ => "Custom",
    };

    public static string ComparisonTitle(SizeComparison comparison) =>
        comparison == SizeComparison.LargerThan ? "is larger than" : "is smaller than";

    /// <summary>"Images", "last 7 days", "larger than 10 MB": one filter as the status line says it.</summary>
    public static string FilterPhrase(SearchFilter filter, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        switch (filter)
        {
            case SearchFilter.OfKind kind: return KindPlural(kind.Kind);
            case SearchFilter.Modified { Range: var range }:
                switch (range.Kind)
                {
                    case DateRangeKind.Today: return "today";
                    case DateRangeKind.Last7Days: return "last 7 days";
                    case DateRangeKind.Last30Days: return "last 30 days";
                    case DateRangeKind.ThisYear: return "this year";
                }
                var a = range.From ?? DateTime.Today;
                var b = range.To ?? a;
                var (from, to) = a <= b ? (a, b) : (b, a);
                var format = culture.DateTimeFormat.ShortDatePattern;
                return from.Date == to.Date ? from.ToString(format, culture) : $"{from.ToString(format, culture)} – {to.ToString(format, culture)}";
            case SearchFilter.OfSize size:
                // the amount as the user set it ("2.5 KB"), not rounded the way the Size column rounds a file
                var amount = $"{size.Amount.ToString("#,0.##", culture)} {size.Unit.Symbol()}";
                return size.Comparison == SizeComparison.LargerThan ? $"larger than {amount}" : $"smaller than {amount}";
        }
        return "";
    }

    /// <summary>"Images · last 7 days" (empty without filters).</summary>
    public static string FilterSummary(IEnumerable<SearchFilter> filters, CultureInfo? culture = null) =>
        string.Join(" · ", filters.Select(f => FilterPhrase(f, culture)));

    /// <summary>The line under a search with the filters after it: "12 results in Downloads and below · Images · last 7 days".</summary>
    public static string Status(int count, bool running, bool truncated, SearchScope scope, string rootName, IReadOnlyList<SearchFilter> filters)
    {
        var line = SearchText.Status(count, running, truncated, scope, rootName);
        return filters.Count == 0 || running ? line : line + " · " + FilterSummary(filters);
    }

    /// <summary>
    /// "Nothing in Downloads or its subfolders has “auth” in its name or contents." (plus "Try removing a filter." while filters
    /// narrow it). Without contents or filters, the plain sentence of a name search.
    /// </summary>
    public static string NothingFound(string query, string rootName, SearchScope scope, SearchMatch match, IReadOnlyList<SearchFilter> filters)
    {
        var what = match == SearchMatch.NameAndContents ? "name or contents" : "name";
        var sentence = scope switch
        {
            SearchScope.Subfolders => $"Nothing in {rootName} or its subfolders has “{query}” in its {what}.",
            SearchScope.Folder => $"Nothing in {rootName} has “{query}” in its {what}.",
            _ => $"The Windows Search index found nothing with “{query}” in its {what}.",
        };
        return filters.Count == 0 ? sentence : sentence + " Try removing a filter.";
    }

    /// <summary>The footnote of a contents search that did not read everything; null when it did.</summary>
    public static string? ContentsNote(int tooLarge, bool limited, ContentSearchOptions? options = null, CultureInfo? culture = null)
    {
        options ??= new ContentSearchOptions();
        culture ??= CultureInfo.CurrentCulture;
        var parts = new List<string>();
        if (tooLarge > 0)
        {
            var limit = ByteText(options.MaxFileBytes);
            parts.Add(tooLarge == 1 ? $"1 file over {limit} was not searched inside."
                : $"{tooLarge.ToString("N0", culture)} files over {limit} were not searched inside.");
        }
        if (limited) parts.Add($"Searching inside files stopped after {ByteText(options.BudgetBytes)}; the rest were matched by name only.");
        return parts.Count == 0 ? null : string.Join(" ", parts);
    }

    /// <summary>"8 MB", "500 MB": the limits in the Size column's units (decimal limits are shown as the round number they are).</summary>
    public static string ByteText(long bytes) => bytes >= 1_000_000_000 ? $"{bytes / 1_000_000_000d:0.##} GB" : $"{bytes / 1_000_000d:0.##} MB";

    /// <summary>The tooltip of a hit found by its text: "3 matches, the first on line 12".</summary>
    public static string MatchSummary(int count, int line, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        return count == 1 ? $"1 match, on line {line.ToString("N0", culture)}"
            : $"{count.ToString("N0", culture)} matches, the first on line {line.ToString("N0", culture)}";
    }
}
