namespace SuperExplorer.Core;

/// <summary>
/// Windows paths as the models keep them: absolute, backslashes, <c>.</c> and <c>..</c> resolved, no trailing backslash except on a
/// drive root (<c>C:\</c>), the drive letter in capitals. Pure string work — nothing here asks the disk, so a path is never rewritten
/// into another spelling of the same place (no link is resolved, no short name expanded). Two spellings that differ only in case are
/// the same folder (<see cref="Same"/>); the case the user or the listing gave is kept for display. Names a user may give are
/// <see cref="FileNaming"/>'s rules; what a Win32 call needs to reach a path is <see cref="ForApi"/>.
/// </summary>
public static class PathUtil
{
    /// <summary>Compares paths the way NTFS does by default: case does not matter.</summary>
    public static readonly StringComparer Comparer = StringComparer.OrdinalIgnoreCase;

    /// <summary>The classic limit of a path (with its terminating zero): the shell and many programs stop here.</summary>
    public const int MaxPath = 260;

    /// <summary>
    /// A normalised absolute path as a Win32 file call must be given it. Past the classic limit (248 for a folder) it needs the
    /// <c>\\?\</c> prefix; so does a name Win32 would otherwise change on the way — one ending in a dot or a space, or a device
    /// name ("aux.c") — which other systems can put on a disk. Everything else is returned as it is.
    /// </summary>
    public static string ForApi(string path)
    {
        if (path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
        return path.Length >= 248 || path.Split('\\').Any(IsRewrittenByWin32) ? Extended(path) : path;
    }

    /// <summary>The <c>\\?\</c> form of a normalised absolute path, whatever its length.</summary>
    public static string Extended(string path)
    {
        if (path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
        return path.StartsWith(@"\\", StringComparison.Ordinal) ? @"\\?\UNC\" + path[2..] : @"\\?\" + path;
    }

    private static bool IsRewrittenByWin32(string part) =>
        part.Length > 0 && (part[^1] is '.' or ' ' || FileNaming.ReservedName(part) != null);

    /// <summary>The canonical form described on the class. A path that is not absolute comes back cleaned but still relative.</summary>
    public static string Normalize(string path)
    {
        // never trim a trailing space: "report " is another file than "report", and an operation on it must not reach that one
        var text = (path ?? "").TrimStart().TrimEnd('\r', '\n', '\t').Replace('/', '\\');
        if (text.Length == 0) return "";
        // the long-path prefixes name the same file: \\?\C:\x and \\?\UNC\server\share\x
        if (text.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase)) text = @"\\" + text[8..];
        else if (text.StartsWith(@"\\?\", StringComparison.Ordinal)) text = text[4..];

        string root;
        string rest;
        if (text.StartsWith(@"\\", StringComparison.Ordinal))
        {
            var parts = text[2..].Split('\\', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length < 2) return @"\\" + string.Join('\\', parts);
            root = $@"\\{parts[0]}\{parts[1]}";
            rest = string.Join('\\', parts.Skip(2));
        }
        else if (text.Length >= 2 && char.IsAsciiLetter(text[0]) && text[1] == ':')
        {
            root = char.ToUpperInvariant(text[0]) + @":\";
            rest = text[2..];
        }
        else
        {
            root = "";
            rest = text;
        }

        var kept = new List<string>();
        foreach (var part in rest.Split('\\', StringSplitOptions.RemoveEmptyEntries))
        {
            if (part == ".") continue;
            if (part == "..")
            {
                if (kept.Count > 0) kept.RemoveAt(kept.Count - 1);
                continue;
            }
            kept.Add(part);
        }
        if (kept.Count == 0) return root;
        var tail = string.Join('\\', kept);
        if (root.Length == 0) return tail;
        return root.EndsWith('\\') ? root + tail : root + "\\" + tail;
    }

    /// <summary>The root a normalised path starts with: <c>C:\</c>, <c>\\server\share</c>, or "" for a relative path.</summary>
    public static string RootOf(string path)
    {
        var p = Normalize(path);
        if (p.StartsWith(@"\\", StringComparison.Ordinal))
        {
            var parts = p[2..].Split('\\');
            return parts.Length >= 2 ? $@"\\{parts[0]}\{parts[1]}" : p;
        }
        return p.Length >= 3 && p[1] == ':' ? p[..3] : "";
    }

    /// <summary>A drive root or a share: there is no folder above it.</summary>
    public static bool IsRoot(string path)
    {
        var p = Normalize(path);
        return p.Length > 0 && Comparer.Equals(p, RootOf(p));
    }

    /// <summary>The folder this one sits in (a root stays itself).</summary>
    public static string Parent(string path)
    {
        var p = Normalize(path);
        if (IsRoot(p)) return p;
        var cut = p.LastIndexOf('\\');
        if (cut < 0) return p;
        var parent = p[..cut];
        // "C:\Users" → "C:\" (the drive root keeps its backslash)
        return parent.Length == 2 && parent[1] == ':' ? parent + "\\" : parent;
    }

    /// <summary>The last component ("notes.md"); for a root the root itself ("C:\").</summary>
    public static string Name(string path)
    {
        var p = Normalize(path);
        if (IsRoot(p)) return p;
        return p[(p.LastIndexOf('\\') + 1)..];
    }

    /// <summary>A folder's path and a name inside it.</summary>
    public static string Combine(string folder, string name)
    {
        var f = Normalize(folder);
        return f.EndsWith('\\') ? f + name : f + "\\" + name;
    }

    /// <summary>Do both spell the same place? (after normalising; case does not matter)</summary>
    public static bool Same(string? a, string? b) => a != null && b != null && Comparer.Equals(Normalize(a), Normalize(b));

    /// <summary>The components of a normalised path, the root first (<c>["C:\", "Users", "me"]</c>).</summary>
    public static IReadOnlyList<string> Components(string path)
    {
        var p = Normalize(path);
        var root = RootOf(p);
        var parts = new List<string>();
        if (root.Length > 0) parts.Add(root);
        parts.AddRange(p[root.Length..].Split('\\', StringSplitOptions.RemoveEmptyEntries));
        return parts;
    }

    /// <summary>Is <paramref name="child"/> strictly inside <paramref name="ancestor"/>? By whole components, never by the start of a name.</summary>
    public static bool IsInside(string child, string ancestor)
    {
        var c = Components(child);
        var a = Components(ancestor);
        if (c.Count <= a.Count || a.Count == 0) return false;
        for (var i = 0; i < a.Count; i++)
            if (!Comparer.Equals(c[i], a[i])) return false;
        return true;
    }
}
