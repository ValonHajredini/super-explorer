using System.Globalization;

namespace SuperExplorer.Core;

// Search filters: the criteria a search result must also meet. Pure: the filter rows only build these values, the walk applies
// them while hits stream in (so the "first 5,000" cap counts what the user would see), and the status line words them.
// Filters combine with AND.

/// <summary>The Kind families the filter offers.</summary>
public enum SearchKind { Folder, Image, Pdf, Document, Code, Archive, Audio, Video }

public static class SearchKinds
{
    /// <summary>Lower-case extensions of each family (no dot). One table answers the walk's cheap pre-check and the final test.</summary>
    private static readonly Dictionary<SearchKind, string[]> Extensions = new()
    {
        [SearchKind.Image] =
        [
            "jpg", "jpeg", "jfif", "png", "gif", "webp", "svg", "heic", "heif", "avif", "tiff", "tif", "bmp", "ico", "icns", "raw", "psd",
            "cr2", "nef", "arw", "dng",
        ],
        [SearchKind.Pdf] = ["pdf"],
        [SearchKind.Document] =
        [
            "txt", "text", "md", "markdown", "rtf", "log", "doc", "docx", "pages", "odt", "ppt", "pptx", "key", "odp", "xls", "xlsx",
            "numbers", "ods", "csv", "tsv", "epub",
        ],
        [SearchKind.Code] =
        [
            "ts", "tsx", "js", "jsx", "mjs", "cjs", "json", "html", "htm", "css", "scss", "sass", "less", "xml", "yml", "yaml", "toml",
            "sql", "py", "rb", "go", "rs", "swift", "java", "kt", "kts", "c", "h", "cc", "cpp", "cxx", "hpp", "m", "mm", "cs", "dart",
            "php", "lua", "vue", "svelte", "sh", "zsh", "bash", "fish", "pl", "r", "scala", "ex", "exs", "hs", "clj", "ini", "gradle",
            "ps1", "psm1", "bat", "cmd", "vb", "fs", "csproj", "sln", "xaml",
        ],
        [SearchKind.Archive] = ["zip", "tar", "gz", "tgz", "bz2", "xz", "zst", "rar", "7z", "dmg", "iso", "pkg", "jar", "cab"],
        [SearchKind.Audio] = ["mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "aif", "aiff", "aifc", "caf", "wma", "mid", "midi"],
        [SearchKind.Video] = ["mp4", "m4v", "mov", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "3gp"],
    };

    private static readonly Dictionary<string, SearchKind> ByExtension =
        Extensions.SelectMany(pair => pair.Value.Select(ext => (ext, kind: pair.Key))).ToDictionary(p => p.ext, p => p.kind);

    /// <summary>The family of a file by its extension; null when the table does not know it.</summary>
    public static SearchKind? FamilyOfExtension(string extension) => ByExtension.TryGetValue(extension, out var kind) ? kind : null;

    /// <summary>The family of an entry: a folder, else its extension's family; null = none of them (a program, an unknown extension).</summary>
    public static SearchKind? FamilyOf(FileEntry entry) => entry.IsDirectory ? SearchKind.Folder : FamilyOfExtension(entry.Extension);

    public static bool Matches(this SearchKind kind, FileEntry entry) => FamilyOf(entry) == kind;
}

/// <summary>What "Date modified" can be. Today is since this morning, the two "last N days" roll (now minus N × 24 h), this year is since 1 January (local time); a custom range is whole days, both ends included.</summary>
public enum DateRangeKind { Today, Last7Days, Last30Days, ThisYear, Custom }

public sealed record SearchDateRange(DateRangeKind Kind, DateTime? From = null, DateTime? To = null)
{
    public static readonly SearchDateRange Today = new(DateRangeKind.Today);
    public static readonly SearchDateRange Last7Days = new(DateRangeKind.Last7Days);
    public static readonly SearchDateRange Last30Days = new(DateRangeKind.Last30Days);
    public static readonly SearchDateRange ThisYear = new(DateRangeKind.ThisYear);

    public static SearchDateRange Custom(DateTime from, DateTime to) => new(DateRangeKind.Custom, from.Date, to.Date);

    /// <summary>Local midnight of a day, as a UTC instant (a midnight that does not exist in a daylight-saving gap is the hour after).</summary>
    private static DateTime StartOfDay(DateTime day, TimeZoneInfo zone)
    {
        var local = DateTime.SpecifyKind(day.Date, DateTimeKind.Unspecified);
        if (zone.IsInvalidTime(local)) local = local.AddHours(1);
        return TimeZoneInfo.ConvertTimeToUtc(local, zone);
    }

    /// <summary>
    /// <c>[from, to)</c> in UTC; either end null is open. A custom range whose ends are the wrong way round is read the right way round.
    /// </summary>
    public (DateTime? From, DateTime? To) Bounds(DateTime nowUtc, TimeZoneInfo? zone = null)
    {
        zone ??= TimeZoneInfo.Local;
        var today = TimeZoneInfo.ConvertTimeFromUtc(DateTime.SpecifyKind(nowUtc, DateTimeKind.Utc), zone).Date;
        switch (Kind)
        {
            case DateRangeKind.Today: return (StartOfDay(today, zone), null);
            case DateRangeKind.Last7Days: return (nowUtc.AddHours(-7 * 24), null);
            case DateRangeKind.Last30Days: return (nowUtc.AddHours(-30 * 24), null);
            case DateRangeKind.ThisYear: return (StartOfDay(new DateTime(today.Year, 1, 1), zone), null);
            default:
                var a = (From ?? today).Date;
                var b = (To ?? today).Date;
                var (first, last) = a <= b ? (a, b) : (b, a);
                return (StartOfDay(first, zone), StartOfDay(last.AddDays(1), zone));
        }
    }

    public bool Contains(DateTime modifiedUtc, DateTime nowUtc, TimeZoneInfo? zone = null)
    {
        var (from, to) = Bounds(nowUtc, zone);
        if (from is { } start && modifiedUtc < start) return false;
        if (to is { } end && modifiedUtc >= end) return false;
        return true;
    }
}

public enum SizeComparison { LargerThan, SmallerThan }

/// <summary>Units of the Size column (Windows counts 1 KB as 1,024 bytes).</summary>
public enum SizeUnit { Kilobytes, Megabytes, Gigabytes }

public static class SizeUnits
{
    public static double Bytes(this SizeUnit unit) => unit switch
    {
        SizeUnit.Kilobytes => 1024d,
        SizeUnit.Megabytes => 1024d * 1024,
        _ => 1024d * 1024 * 1024,
    };

    public static string Symbol(this SizeUnit unit) => unit switch { SizeUnit.Kilobytes => "KB", SizeUnit.Megabytes => "MB", _ => "GB" };
}

/// <summary>What a filter row is about (the row's first pop-up).</summary>
public enum SearchFilterAttribute { Kind, Modified, Size }

/// <summary>One criterion. Records, so two equal filters are equal (a change restarts the walk, a repeat does not).</summary>
public abstract record SearchFilter
{
    public abstract SearchFilterAttribute Attribute { get; }

    public sealed record OfKind(SearchKind Kind) : SearchFilter
    {
        public override SearchFilterAttribute Attribute => SearchFilterAttribute.Kind;
    }

    public sealed record Modified(SearchDateRange Range) : SearchFilter
    {
        public override SearchFilterAttribute Attribute => SearchFilterAttribute.Modified;
    }

    public sealed record OfSize(SizeComparison Comparison, double Amount, SizeUnit Unit) : SearchFilter
    {
        public override SearchFilterAttribute Attribute => SearchFilterAttribute.Size;

        /// <summary>The bytes of the amount; null for a number that is no size.</summary>
        public long? Bytes
        {
            get
            {
                var value = Amount * Unit.Bytes();
                return double.IsFinite(value) ? (long)Math.Round(Math.Max(0, Math.Min(value, long.MaxValue / 2d))) : null;
            }
        }
    }

    /// <summary>The row a fresh "Add filter" starts with: Kind is Image, modified in the last 7 days, larger than 1 MB.</summary>
    public static SearchFilter Starter(SearchFilterAttribute attribute) => attribute switch
    {
        SearchFilterAttribute.Kind => new OfKind(SearchKind.Image),
        SearchFilterAttribute.Modified => new Modified(SearchDateRange.Last7Days),
        _ => new OfSize(SizeComparison.LargerThan, 1, SizeUnit.Megabytes),
    };
}

/// <summary>A list of filters ready to test entries (the clock read once, so a long walk judges every entry against the same "now").</summary>
public sealed class SearchFilterSet
{
    public static readonly SearchFilterSet None = new([]);

    private readonly DateTime nowUtc;
    private readonly TimeZoneInfo zone;

    public SearchFilterSet(IEnumerable<SearchFilter> filters, DateTime? nowUtc = null, TimeZoneInfo? zone = null)
    {
        Filters = filters.ToList();
        this.nowUtc = nowUtc ?? DateTime.UtcNow;
        this.zone = zone ?? TimeZoneInfo.Local;
    }

    public IReadOnlyList<SearchFilter> Filters { get; }
    public bool IsEmpty => Filters.Count == 0;

    /// <summary>
    /// Does the entry pass EVERY filter? A folder passes Kind "Folder" and a date range, never a Size (it has none); a file never
    /// passes Kind "Folder".
    /// </summary>
    public bool Accepts(FileEntry entry)
    {
        foreach (var filter in Filters)
            switch (filter)
            {
                case SearchFilter.OfKind kind:
                    if (!kind.Kind.Matches(entry)) return false;
                    break;
                case SearchFilter.Modified modified:
                    if (entry.Modified is not { } at || !modified.Range.Contains(at, nowUtc, zone)) return false;
                    break;
                case SearchFilter.OfSize size:
                    if (entry.IsDirectory || entry.Size is not { } bytes || size.Bytes is not { } limit || !Passes(bytes, size.Comparison, limit)) return false;
                    break;
            }
        return true;
    }

    /// <summary>
    /// A cheap early "no" from a file's extension alone, for the content walk (so it never opens a file the Kind filter will refuse).
    /// Only says yes when <see cref="Accepts"/> is sure to refuse it: an extension the table does not know is never rejected here.
    /// </summary>
    public bool RejectsExtension(string extension)
    {
        foreach (var filter in Filters)
        {
            if (filter is not SearchFilter.OfKind kind) continue;
            if (kind.Kind == SearchKind.Folder) return true; // a regular file is never a folder
            if (SearchKinds.FamilyOfExtension(extension) is { } family && family != kind.Kind) return true;
        }
        return false;
    }

    /// <summary>The same for a file's size and modification time (already known from the listing), before it is opened.</summary>
    public bool Rejects(long size, DateTime modifiedUtc)
    {
        foreach (var filter in Filters)
            switch (filter)
            {
                case SearchFilter.Modified modified when !modified.Range.Contains(modifiedUtc, nowUtc, zone): return true;
                case SearchFilter.OfSize s when s.Bytes is not { } limit || !Passes(size, s.Comparison, limit): return true;
            }
        return false;
    }

    private static bool Passes(long size, SizeComparison comparison, long limit) =>
        comparison == SizeComparison.LargerThan ? size > limit : size < limit;
}

/// <summary>Rows of filters: the rules the filter panel and its commands share.</summary>
public static class SearchFilters
{
    /// <summary>
    /// The amount of a Size row as the user typed it: "2.5" and "2,5" both mean two and a half (either separator, whatever the
    /// region); "1,000,000" and "1.000,5" read the separators that come more than once, or before the last other one, as grouping.
    /// A negative number, a number too big to be a size, or anything that is not a number is null.
    /// </summary>
    public static double? ParseAmount(string text)
    {
        var t = new string(text.Where(c => !char.IsWhiteSpace(c) && c is not (' ' or ' ' or '\'' or '’')).ToArray());
        if (t.Length == 0 || !t.All(c => c is >= '0' and <= '9' or '.' or ',')) return null;
        var commas = t.Count(c => c == ',');
        var dots = t.Count(c => c == '.');
        if (commas > 0 && dots > 0)
        {
            // both kinds: the one that comes last is the decimal separator, the other groups thousands
            var decimalSeparator = t.LastIndexOf(',') > t.LastIndexOf('.') ? ',' : '.';
            var grouping = decimalSeparator == ',' ? '.' : ',';
            t = t.Replace(grouping.ToString(), "");
            if (t.Count(c => c == decimalSeparator) > 1) return null;
            t = t.Replace(decimalSeparator, '.');
        }
        else if (commas + dots > 1) t = t.Replace(",", "").Replace(".", ""); // "1,000,000": only grouping
        else t = t.Replace(',', '.');
        return double.TryParse(t, NumberStyles.Float, CultureInfo.InvariantCulture, out var value) && double.IsFinite(value) && value is >= 0 and <= 1_000_000
            ? value : null;
    }

    /// <summary>At most one filter per attribute: two Kind rows could never both hold. The first one of an attribute wins.</summary>
    public static IReadOnlyList<SearchFilter> Normalized(IEnumerable<SearchFilter> filters)
    {
        var seen = new HashSet<SearchFilterAttribute>();
        return filters.Where(f => seen.Add(f.Attribute)).ToList();
    }

    /// <summary>The attribute "Add filter" adds next (the first one no row has yet); null when every attribute has its row.</summary>
    public static SearchFilterAttribute? NextAttribute(IEnumerable<SearchFilter> filters)
    {
        var used = filters.Select(f => f.Attribute).ToHashSet();
        foreach (var attribute in Enum.GetValues<SearchFilterAttribute>())
            if (!used.Contains(attribute)) return attribute;
        return null;
    }

    /// <summary>
    /// The row at <paramref name="index"/> as the row for <paramref name="attribute"/> (its first pop-up changed): the same position, a
    /// fresh starter of the new attribute. Choosing an attribute another row already has changes nothing.
    /// </summary>
    public static IReadOnlyList<SearchFilter> Changing(IReadOnlyList<SearchFilter> filters, int index, SearchFilterAttribute attribute)
    {
        if (index < 0 || index >= filters.Count || filters[index].Attribute == attribute) return filters;
        if (filters.Any(f => f.Attribute == attribute)) return filters;
        var next = filters.ToList();
        next[index] = SearchFilter.Starter(attribute);
        return next;
    }

    /// <summary>The filter written as text, for the commands of a test and the state it reads (<c>kind:image</c>, <c>modified:last7Days</c>, <c>modified:custom:2026-01-01:2026-02-01</c>, <c>size:largerThan:1:megabytes</c>).</summary>
    public static string Describe(SearchFilter filter) => filter switch
    {
        SearchFilter.OfKind k => "kind:" + k.Kind.ToString().ToLowerInvariant(),
        SearchFilter.Modified { Range: { Kind: DateRangeKind.Custom } r } =>
            $"modified:custom:{r.From:yyyy-MM-dd}:{r.To:yyyy-MM-dd}",
        SearchFilter.Modified m => "modified:" + char.ToLowerInvariant(m.Range.Kind.ToString()[0]) + m.Range.Kind.ToString()[1..],
        SearchFilter.OfSize s => FormattableString.Invariant($"size:{char.ToLowerInvariant(s.Comparison.ToString()[0])}{s.Comparison.ToString()[1..]}:{s.Amount}:{s.Unit.ToString().ToLowerInvariant()}"),
        _ => "",
    };

    /// <summary>The inverse of <see cref="Describe"/>; null for text that is no filter.</summary>
    public static SearchFilter? Parse(string text)
    {
        var parts = text.Split(':');
        try
        {
            switch (parts[0])
            {
                case "kind" when parts.Length == 2 && Enum.TryParse<SearchKind>(parts[1], true, out var kind):
                    return new SearchFilter.OfKind(kind);
                case "modified" when parts.Length == 4 && parts[1] == "custom":
                    return new SearchFilter.Modified(SearchDateRange.Custom(
                        DateTime.ParseExact(parts[2], "yyyy-MM-dd", CultureInfo.InvariantCulture),
                        DateTime.ParseExact(parts[3], "yyyy-MM-dd", CultureInfo.InvariantCulture)));
                case "modified" when parts.Length == 2 && Enum.TryParse<DateRangeKind>(parts[1], true, out var range) && range != DateRangeKind.Custom:
                    return new SearchFilter.Modified(new SearchDateRange(range));
                case "size" when parts.Length == 4 && Enum.TryParse<SizeComparison>(parts[1], true, out var comparison)
                                 && Enum.TryParse<SizeUnit>(parts[3], true, out var unit)
                                 && double.TryParse(parts[2], NumberStyles.Float, CultureInfo.InvariantCulture, out var amount):
                    return new SearchFilter.OfSize(comparison, amount, unit);
            }
        }
        catch (FormatException) { }
        return null;
    }
}
