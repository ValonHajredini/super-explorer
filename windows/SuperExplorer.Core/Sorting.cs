using System.Globalization;

namespace SuperExplorer.Core;

public enum SortKey { Name, DateModified, Kind, Size, DateCreated, Folder }

public readonly record struct SortSpec(SortKey Key, bool Ascending = true)
{
    /// <summary>Explorer's default: by name, A → Z.</summary>
    public static readonly SortSpec Default = new(SortKey.Name);

    /// <summary>The direction a column starts in on the first click of its header: names and types A → Z, dates and sizes biggest / newest first.</summary>
    public static SortSpec FirstClick(SortKey key) => key switch
    {
        SortKey.Name or SortKey.Kind or SortKey.Folder => new SortSpec(key, true),
        _ => new SortSpec(key, false),
    };
}

/// <summary>
/// Explorer's order. Names compare "logically" — digit runs as numbers ("file2" before "file10"), case ignored. The judge of that on
/// Windows is the shell's <c>StrCmpLogicalW</c>, which lives in SuperExplorer.Shell (<c>LogicalNameComparer</c>) and is handed in as
/// <c>names</c>; <see cref="NaturalNameComparer"/> is the same rule in plain .NET for code and tests that have no shell.
/// </summary>
public static class ExplorerOrder
{
    /// <summary>
    /// Sorts <paramref name="entries"/> by <paramref name="by"/> (the default: by name, A → Z). With <paramref name="foldersFirst"/> (Explorer's way; the Mac mixes
    /// them) folders form their own block: on top while ascending, at the bottom while descending — reversing a column reverses the
    /// whole list, as in Explorer. Ties fall back to the name (always A → Z, so equal rows do not flip when the direction changes),
    /// then to the path, so the order is total and the same after every refresh.
    /// </summary>
    public static List<FileEntry> Sorted(
        IEnumerable<FileEntry> entries, SortSpec? by = null, bool foldersFirst = true, IComparer<string>? names = null)
    {
        var spec = by ?? SortSpec.Default;
        var byName = names ?? NaturalNameComparer.Instance;
        var all = entries as IReadOnlyList<FileEntry> ?? entries.ToList();
        // a big folder: a quick pass in plain .NET first, so that the exact comparison has little left to do
        var list = all.Count >= FastOrder.Threshold ? FastOrder.Order(all, spec, foldersFirst, byName) : all.ToList();
        FastOrder.Refine(list, (a, b) =>
        {
            if (foldersFirst && a.IsDirectory != b.IsDirectory)
                return (a.IsDirectory ? -1 : 1) * (spec.Ascending ? 1 : -1);
            var order = Primary(a, b, spec.Key, byName);
            if (order != 0) return spec.Ascending ? order : -order;
            // for the name column the direction applies to the name itself; for every other column the tie-break stays A → Z
            var name = byName.Compare(a.Name, b.Name);
            if (name != 0) return name;
            return string.CompareOrdinal(a.Path, b.Path);
        });
        return list;
    }

    private static int Primary(FileEntry a, FileEntry b, SortKey key, IComparer<string> names) => key switch
    {
        SortKey.Name => names.Compare(a.Name, b.Name),
        SortKey.DateModified => CompareOptional(a.Modified, b.Modified),
        SortKey.DateCreated => CompareOptional(a.Created, b.Created),
        SortKey.Kind => names.Compare(a.Kind, b.Kind),
        // an unknown size (a folder) is never in the middle: nothing sorts before everything
        SortKey.Size => CompareOptional(a.Size, b.Size),
        // a search's results: the folder each hit lives in
        SortKey.Folder => names.Compare(PathUtil.Parent(a.Path), PathUtil.Parent(b.Path)),
        _ => 0,
    };

    private static int CompareOptional<T>(T? a, T? b) where T : struct, IComparable<T> => (a, b) switch
    {
        (null, null) => 0,
        (null, _) => -1,
        (_, null) => 1,
        _ => a.Value.CompareTo(b.Value),
    };
}

/// <summary>
/// "Logical" name order without the shell: runs of digits compare as numbers, everything else by the invariant culture ignoring
/// case (so "éclair" sorts with the e's, not after "Zebra"). Names that are equal that way are told apart ordinally, so the order
/// is total.
/// </summary>
public sealed class NaturalNameComparer : IComparer<string>
{
    public static readonly NaturalNameComparer Instance = new();
    private static readonly CompareInfo Invariant = CultureInfo.InvariantCulture.CompareInfo;

    public int Compare(string? x, string? y)
    {
        if (ReferenceEquals(x, y)) return 0;
        if (x is null) return -1;
        if (y is null) return 1;
        int i = 0, j = 0;
        while (i < x.Length && j < y.Length)
        {
            var xDigit = char.IsAsciiDigit(x[i]);
            var yDigit = char.IsAsciiDigit(y[j]);
            int iEnd = i, jEnd = j;
            if (xDigit && yDigit)
            {
                while (iEnd < x.Length && char.IsAsciiDigit(x[iEnd])) iEnd++;
                while (jEnd < y.Length && char.IsAsciiDigit(y[jEnd])) jEnd++;
                var numbers = CompareNumbers(x.AsSpan(i, iEnd - i), y.AsSpan(j, jEnd - j));
                if (numbers != 0) return numbers;
            }
            else if (xDigit != yDigit)
            {
                // a number sorts before a letter ("1.txt" before "a.txt"); punctuation is left to the culture
                while (iEnd < x.Length && char.IsAsciiDigit(x[iEnd]) == xDigit) iEnd++;
                while (jEnd < y.Length && char.IsAsciiDigit(y[jEnd]) == yDigit) jEnd++;
                var mixed = Invariant.Compare(x, i, iEnd - i, y, j, jEnd - j, CompareOptions.IgnoreCase);
                if (mixed != 0) return mixed;
            }
            else
            {
                while (iEnd < x.Length && !char.IsAsciiDigit(x[iEnd])) iEnd++;
                while (jEnd < y.Length && !char.IsAsciiDigit(y[jEnd])) jEnd++;
                var text = Invariant.Compare(x, i, iEnd - i, y, j, jEnd - j, CompareOptions.IgnoreCase);
                if (text != 0) return text;
            }
            i = iEnd;
            j = jEnd;
        }
        if (i < x.Length) return 1;
        if (j < y.Length) return -1;
        return string.CompareOrdinal(x, y);
    }

    /// <summary>
    /// Two runs of digits as numbers of any length: without leading zeros the longer one is bigger. The same number written with
    /// more leading zeros comes first ("a01" before "a1"), as the shell has it.
    /// </summary>
    private static int CompareNumbers(ReadOnlySpan<char> a, ReadOnlySpan<char> b)
    {
        var x = a.TrimStart('0');
        var y = b.TrimStart('0');
        if (x.Length != y.Length) return x.Length < y.Length ? -1 : 1;
        var digits = Math.Sign(x.SequenceCompareTo(y));
        if (digits != 0) return digits;
        return a.Length == b.Length ? 0 : (a.Length > b.Length ? -1 : 1);
    }
}
