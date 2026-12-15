namespace SuperExplorer.Core;

/// <summary>
/// The rules that keep an extraction inside its folder ("zip-slip"), decided on names alone so they are unit-tested without a file:
/// an entry may only be a plain path below the destination, every part of it a name Windows can give, and a link may only point at
/// something below it that is not itself reached through another link. The extractor applies them to the whole archive before the
/// first byte is written.
/// </summary>
public static class ZipPaths
{
    /// <summary>Deeper than any real project, and short enough for the 260 characters most programs still stop at once the folder is added.</summary>
    public const int DepthLimit = 128, LengthLimit = 1024;

    /// <summary>
    /// The folders and name of an entry below the destination ("a/b/c.txt" → a, b, c.txt; empty and "." parts dropped; "\" is a
    /// separator, as Windows takes it), or why the name is refused: an absolute path, a drive, a stream (":"), "..", a NUL, a name
    /// Windows can't give.
    /// </summary>
    public static (IReadOnlyList<string>? Parts, ZipErrorKind? Error, ZipUnsafeReason? Reason) Components(string name)
    {
        if (name.Contains('\0')) return (null, ZipErrorKind.Unsafe, ZipUnsafeReason.NulByte);
        if (name.StartsWith('/') || name.StartsWith('\\')) return (null, ZipErrorKind.Unsafe, ZipUnsafeReason.AbsolutePath);
        // "C:\x", "C:x" and "file.txt:stream" all name something a drive or a stream decides, not the folder
        if (name.Contains(':')) return (null, ZipErrorKind.Unsafe, ZipUnsafeReason.AbsolutePath);
        var parts = new List<string>();
        foreach (var part in name.Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries))
        {
            if (part == ".") continue;
            // Windows drops trailing dots and spaces, so ".. " and "..." are the parent too
            if (part.TrimEnd('.', ' ').Length == 0) return (null, ZipErrorKind.Unsafe, ZipUnsafeReason.ParentTraversal);
            if (FileNaming.Problem(part) != null) return (null, ZipErrorKind.BadName, null);
            parts.Add(part);
        }
        return (parts, null, null);
    }

    /// <summary>How Windows compares names: the key a set of paths is kept under, so "Link" and "link\x" meet.</summary>
    public static string Key(IEnumerable<string> components) => string.Join('/', components).ToUpperInvariant();

    /// <summary>
    /// Why a link at <paramref name="link"/> (its components below the destination) may not point at <paramref name="target"/>, or
    /// null when it may. Accepted: a relative target that never climbs above the extracted folder and goes through no other link of
    /// the archive. <paramref name="floor"/> = how many leading components of the link ARE the extracted folder: 1 when the archive's
    /// lone top folder is the result (a link must not leave it even to come back: it may land as "name (2)").
    /// </summary>
    public static ZipUnsafeReason? LinkProblem(string target, IReadOnlyList<string> link, ISet<string> links, int floor = 0)
    {
        if (target.Contains('\0')) return ZipUnsafeReason.NulByte;
        if (target.Length == 0 || target.StartsWith('/') || target.StartsWith('\\') || target.Contains(':')) return ZipUnsafeReason.LinkPointsOut;
        var stack = link.Take(link.Count - 1).ToList();
        var parts = target.Split(['/', '\\'], StringSplitOptions.RemoveEmptyEntries).Where(p => p != ".").ToList();
        for (var index = 0; index < parts.Count; index++)
        {
            if (parts[index] == "..")
            {
                if (stack.Count <= floor) return ZipUnsafeReason.LinkPointsOut;
                stack.RemoveAt(stack.Count - 1);
            }
            else
            {
                stack.Add(parts[index]);
                // going on from a link: the rest of the path means what that link says, which this check cannot see
                if (index < parts.Count - 1 && links.Contains(Key(stack))) return ZipUnsafeReason.LinkPointsOut;
            }
        }
        return null;
    }

    /// <summary>Does the path of an entry run through one of the archive's own links (link → dir, then link/file)?</summary>
    public static bool RunsThroughLink(IReadOnlyList<string> components, ISet<string> links)
    {
        for (var end = 1; end < components.Count; end++)
            if (links.Contains(Key(components.Take(end)))) return true;
        return false;
    }
}
