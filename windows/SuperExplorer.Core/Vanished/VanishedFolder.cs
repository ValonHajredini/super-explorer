namespace SuperExplorer.Core;

/// <summary>Where a folder went: the nearest folder above it that exists, and where it was renamed to (when it was).</summary>
public sealed record VanishedResolution(string Ancestor, string? Moved = null)
{
    /// <summary>The folder the pane goes to.</summary>
    public string Target => Moved ?? Ancestor;
}

/// <summary>One folder that was renamed or moved: panes, their history and their selection follow it.</summary>
public sealed record PathMove(string From, string To);

/// <summary>
/// A folder a pane shows was deleted, or renamed / moved, by something other than Super Explorer (the Mac's R1). The pane steps to
/// where the folder went — a rename: the same place under a new name, found by file identity (volume serial + file id) — or else
/// to the nearest folder above it that still exists. These are the rules; the app side (<c>Features/Vanished</c>) watches the
/// panes, waits, asks the disk and moves them. Super Explorer's own moves are not this feature's business: they tell the panes
/// first, and after the settle a pane that is no longer on the dead path is left alone.
/// </summary>
public static class VanishedFolder
{
    /// <summary>How long a vanished folder is left alone before its panes move (<c>SE_VANISHED_SETTLE_MS</c> under test).</summary>
    public const int SettleMilliseconds = 600;
    /// <summary>A folder that came back is read again at most this often (it may list as gone again and again).</summary>
    public const int ReviveAgainMilliseconds = 10_000;
    /// <summary>The most sub-folders of the surviving folder looked at when a renamed folder is searched for.</summary>
    public const int MaxScanned = 50_000;

    /// <summary>What the notice says: where a renamed folder went, or that it is gone (the pane stepped up).</summary>
    public static string Message(string path, string? moved) =>
        moved == null ? $"“{PathUtil.Name(path)}” was moved or deleted" : $"Followed “{PathUtil.Name(path)}” to “{PathUtil.Name(moved)}”";

    /// <summary>
    /// The folder that actually went: the first one below <paramref name="ancestor"/> on the way to <paramref name="path"/>. A pane deep
    /// inside a deleted tree says the tree's name, not its own. A path that is not below the ancestor (the pane went home because its
    /// whole drive is gone) is its own.
    /// </summary>
    public static string GoneFolder(string path, string ancestor)
    {
        var p = PathUtil.Normalize(path);
        var a = PathUtil.Normalize(ancestor);
        if (!PathUtil.IsInside(p, a)) return p;
        var next = PathUtil.Components(p)[PathUtil.Components(a).Count];
        return PathUtil.Combine(a, next);
    }

    /// <summary>
    /// Where did the folder that disappeared from <paramref name="path"/> go? <paramref name="identity"/> = who it was while it was there;
    /// without it a rename cannot be told from a delete. Blocking disk work (<paramref name="isFolder"/>, <paramref name="subfolders"/>,
    /// <paramref name="probe"/>): off the UI thread.
    /// When the drive is gone (nothing above the folder exists), or all that is left is where drives are mounted
    /// (<paramref name="mountRoots"/>), that says nothing about where the user was: the pane goes <paramref name="home"/>.
    /// </summary>
    public static VanishedResolution Resolve(
        string path, FileIdentity? identity, string? home, IReadOnlyList<string> mountRoots, Func<string, bool> isFolder,
        Func<string, IEnumerable<string>> subfolders, IFileProbe probe)
    {
        var dead = PathUtil.Normalize(path);
        var ancestor = SessionSanitizer.NearestExistingFolder(PathUtil.Parent(dead), isFolder);
        if (identity != null && RenamedFolder(identity.Value, ancestor, subfolders, probe) is { } moved)
            return new VanishedResolution(ancestor, moved);
        var lostItsDrive = !isFolder(ancestor) || mountRoots.Any(r => PathUtil.Same(r, ancestor));
        if (lostItsDrive && home != null && isFolder(home)) return new VanishedResolution(PathUtil.Normalize(home));
        return new VanishedResolution(ancestor);
    }

    /// <summary>
    /// The sub-folder of <paramref name="ancestor"/> whose identity is <paramref name="identity"/> (a rename keeps the file id; a
    /// delete, or a move to another folder, leaves no such child). Real folders only: a link that points at it is not it.
    /// </summary>
    public static string? RenamedFolder(FileIdentity identity, string ancestor, Func<string, IEnumerable<string>> subfolders, IFileProbe probe)
    {
        // a drive without lasting ids names a folder by its path: nothing else can be it
        if (identity.Key.StartsWith("path:", StringComparison.Ordinal)) return null;
        var scanned = 0;
        foreach (var child in subfolders(ancestor))
        {
            if (++scanned > MaxScanned) return null;
            var facts = probe.Look(child, followLink: false);
            if (facts is { IsDirectory: true, IsLink: false } && facts.Identity == identity) return PathUtil.Normalize(child);
        }
        return null;
    }
}

/// <summary>
/// "It is back" answers: a folder that listed as gone but exists again (an atomic save, <c>git checkout</c>, an undo) stays, and its
/// listing is read afresh — once in a while, never for ever (a folder that was read a moment ago is looked at again when its turn comes).
/// </summary>
public sealed class ReviveGate(int againMilliseconds = VanishedFolder.ReviveAgainMilliseconds)
{
    private readonly Dictionary<string, DateTime> revived = new(PathUtil.Comparer);

    /// <summary>Null = read the folder again now (and it is noted); a number = look again in that many milliseconds.</summary>
    public int? Ask(string path, DateTime now)
    {
        foreach (var old in revived.Where(r => (now - r.Value).TotalMilliseconds >= againMilliseconds).Select(r => r.Key).ToList())
            revived.Remove(old);
        if (revived.TryGetValue(path, out var last))
            return Math.Max(1, (int)Math.Ceiling(againMilliseconds - (now - last).TotalMilliseconds));
        revived[path] = now;
        return null;
    }
}
