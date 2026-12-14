using Windows.Win32;

namespace SuperExplorer.Shell;

/// <summary>
/// Explorer's own name order: the shell's <c>StrCmpLogicalW</c> — digit runs as numbers ("file2" before "file10"), case ignored.
/// Names it calls equal ("a" and "A") are told apart ordinally, so a sort has one result.
/// </summary>
public sealed class LogicalNameComparer : IComparer<string>
{
    public static readonly LogicalNameComparer Instance = new();

    public unsafe int Compare(string? x, string? y)
    {
        if (ReferenceEquals(x, y)) return 0;
        if (x is null) return -1;
        if (y is null) return 1;
        int order;
        fixed (char* a = x)
        fixed (char* b = y)
            order = PInvoke.StrCmpLogical(a, b);
        return order != 0 ? order : string.CompareOrdinal(x, y);
    }
}
