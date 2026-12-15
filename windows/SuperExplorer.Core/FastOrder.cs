using System.Runtime.CompilerServices;

namespace SuperExplorer.Core;

/// <summary>
/// A fast, approximate version of <see cref="ExplorerOrder"/> for big folders, and the sort that makes it exact.
///
/// Explorer's order is the shell's <c>StrCmpLogicalW</c>: a call into Windows for each of ~1.7 million comparisons of a
/// 100,000-file sort. This lays the same rules out for ASCII names (punctuation before digits before letters, hyphen and
/// apostrophe skipped until nothing else differs, digit runs as numbers, case ignored) in plain .NET; a name with other characters
/// goes to the real comparison. It is only a first pass: <see cref="Refine{T}"/> then sorts its output with the exact comparison,
/// which on an almost sorted list is little more than one look at every neighbour. A rule written slightly wrong here costs time,
/// never correctness.
/// </summary>
public static class FastOrder
{
    /// <summary>From this many entries the fast pass pays for itself.</summary>
    public const int Threshold = 2_000;

    /// <summary>The entries in the order the fast rules put them.</summary>
    public static List<FileEntry> Order(IReadOnlyList<FileEntry> entries, SortSpec spec, bool foldersFirst, IComparer<string> names)
    {
        var list = new List<FileEntry>(entries);
        // a handful of different kinds: order those once with the real comparison and compare ranks
        var kindRank = new Dictionary<string, int>(StringComparer.Ordinal);
        if (spec.Key == SortKey.Kind)
        {
            var kinds = list.Select(e => e.Kind).Distinct(StringComparer.Ordinal).ToList();
            kinds.Sort(names);
            var rank = 0;
            for (var i = 0; i < kinds.Count; i++)
            {
                if (i > 0 && names.Compare(kinds[i - 1], kinds[i]) != 0) rank++;
                kindRank[kinds[i]] = rank;
            }
        }
        var direction = spec.Ascending ? 1 : -1;
        Refine(list, [MethodImpl(MethodImplOptions.AggressiveOptimization)] (a, b) =>
        {
            if (foldersFirst && a.IsDirectory != b.IsDirectory) return (a.IsDirectory ? -1 : 1) * direction;
            var order = spec.Key switch
            {
                SortKey.Name => Names(a.Name, b.Name, names),
                SortKey.DateModified => Nullable.Compare(a.Modified, b.Modified),
                SortKey.DateCreated => Nullable.Compare(a.Created, b.Created),
                SortKey.Size => Nullable.Compare(a.Size, b.Size),
                SortKey.Kind => kindRank[a.Kind].CompareTo(kindRank[b.Kind]),
                SortKey.Folder => names.Compare(PathUtil.Parent(a.Path), PathUtil.Parent(b.Path)),
                _ => 0,
            };
            if (order != 0) return order * direction;
            var name = Names(a.Name, b.Name, names);
            return name != 0 ? name : string.CompareOrdinal(a.Path, b.Path);
        });
        return list;
    }

    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private static int Names(string a, string b, IComparer<string> exact) => IsPlain(a) && IsPlain(b) ? Ascii(a, b) : exact.Compare(a, b);

    private static bool IsPlain(string name) => !name.AsSpan().ContainsAnyExceptInRange(' ', '~');

    /// <summary>Punctuation in the order <c>StrCmpLogicalW</c> puts it (measured), before digits, before letters.</summary>
    private const string Punctuation = " !\"#$%&()*,./:;?@[\\]^_`{|}~+<=>";

    private static readonly byte[] Weights = MakeWeights();

    private static byte[] MakeWeights()
    {
        var weights = new byte[128];
        for (var i = 0; i < Punctuation.Length; i++) weights[Punctuation[i]] = (byte)(10 + i);
        for (var c = '0'; c <= '9'; c++) weights[c] = 100;
        for (var c = 'a'; c <= 'z'; c++) weights[c] = weights[char.ToUpperInvariant(c)] = (byte)(120 + c - 'a');
        return weights;
    }

    private static bool IsSkipped(char c) => c is '-' or '\'';

    /// <summary>Two ASCII names as Explorer compares them.</summary>
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public static int Ascii(string a, string b)
    {
        int i = 0, j = 0, zeros = 0, skipped = 0;
        while (true)
        {
            while (i < a.Length && IsSkipped(a[i])) { i++; skipped++; }
            while (j < b.Length && IsSkipped(b[j])) { j++; skipped--; }
            if (i >= a.Length || j >= b.Length) break;
            char x = a[i], y = b[j];
            if (char.IsAsciiDigit(x) && char.IsAsciiDigit(y))
            {
                int iEnd = i, jEnd = j;
                while (iEnd < a.Length && char.IsAsciiDigit(a[iEnd])) iEnd++;
                while (jEnd < b.Length && char.IsAsciiDigit(b[jEnd])) jEnd++;
                int iz = i, jz = j;
                while (iz < iEnd - 1 && a[iz] == '0') iz++;
                while (jz < jEnd - 1 && b[jz] == '0') jz++;
                if (iEnd - iz != jEnd - jz) return (iEnd - iz).CompareTo(jEnd - jz);
                var digits = a.AsSpan(iz, iEnd - iz).SequenceCompareTo(b.AsSpan(jz, jEnd - jz));
                if (digits != 0) return Math.Sign(digits);
                if (zeros == 0) zeros = (jz - j).CompareTo(iz - i); // more leading zeros first
                i = iEnd;
                j = jEnd;
                continue;
            }
            var (wx, wy) = (Weights[x], Weights[y]);
            if (wx != wy) return wx.CompareTo(wy);
            i++;
            j++;
        }
        if (i < a.Length) return 1;
        if (j < b.Length) return -1;
        if (zeros != 0) return zeros;
        // the one with fewer hyphens and apostrophes first ("coop" before "co-op")
        if (skipped != 0) return Math.Sign(skipped);
        return Math.Sign(string.CompareOrdinal(a, b));
    }

    /// <summary>
    /// A stable merge sort that starts from the runs already in order: a sorted list costs one comparison per neighbour, a list
    /// with a few things out of place little more. It never fails on a comparison that contradicts itself (<c>List.Sort</c> may).
    /// </summary>
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public static void Refine<T>(List<T> list, Comparison<T> compare)
    {
        var count = list.Count;
        if (count < 2) return;
        var source = list.ToArray();
        // where each run starts; short ones are made longer by insertion
        const int shortest = 16;
        var runs = new List<int>();
        var start = 0;
        while (start < count)
        {
            runs.Add(start);
            var end = start + 1;
            while (end < count && compare(source[end - 1], source[end]) <= 0) end++;
            for (var stop = Math.Min(start + shortest, count); end < stop; end++)
            {
                var value = source[end];
                var at = end - 1;
                while (at >= start && compare(source[at], value) > 0) { source[at + 1] = source[at]; at--; }
                source[at + 1] = value;
            }
            start = end;
        }
        var target = new T[count];
        runs.Add(count);
        while (runs.Count > 2)
        {
            var merged = new List<int>();
            var r = 0;
            for (; r + 2 < runs.Count; r += 2)
            {
                int left = runs[r], middle = runs[r + 1], right = runs[r + 2];
                merged.Add(left);
                if (compare(source[middle - 1], source[middle]) <= 0) { Array.Copy(source, left, target, left, right - left); continue; }
                int l = left, m = middle, o = left;
                while (l < middle && m < right) target[o++] = compare(source[m], source[l]) < 0 ? source[m++] : source[l++];
                while (l < middle) target[o++] = source[l++];
                while (m < right) target[o++] = source[m++];
            }
            if (r + 1 < runs.Count) // an odd run out
            {
                merged.Add(runs[r]);
                Array.Copy(source, runs[r], target, runs[r], count - runs[r]);
            }
            merged.Add(count);
            runs = merged;
            (source, target) = (target, source);
        }
        for (var i = 0; i < count; i++) list[i] = source[i];
    }
}
