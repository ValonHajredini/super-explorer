using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>
/// <c>settings\dropstack.json</c>. Read leniently: a file from another build, a hand-edited one or a damaged item must never cost
/// the user the stack (an unknown field is ignored, a missing one takes its default, a bad item is dropped).
/// </summary>
public sealed record DropStackFile(IReadOnlyList<string> Items, bool KeepAfterMove = false, bool Expanded = true)
{
    public const int CurrentVersion = 1;
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    public string ToJson() => JsonSerializer.Serialize(new
    {
        version = CurrentVersion,
        items = Items.Select(p => new { path = p }).ToList(),
        keepAfterMove = KeepAfterMove,
        expanded = Expanded,
    }, Json);

    public static DropStackFile FromJson(string? json)
    {
        var items = new List<string>();
        bool keep = false, expanded = true;
        if (string.IsNullOrWhiteSpace(json)) return new DropStackFile(items);
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind != JsonValueKind.Object) return new DropStackFile(items);
            var root = document.RootElement;
            if (root.TryGetProperty("items", out var list) && list.ValueKind == JsonValueKind.Array)
                foreach (var item in list.EnumerateArray())
                    if (item.ValueKind == JsonValueKind.Object && item.TryGetProperty("path", out var p) && p.ValueKind == JsonValueKind.String
                        && p.GetString() is { Length: > 0 } path)
                        items.Add(path);
            if (root.TryGetProperty("keepAfterMove", out var k) && k.ValueKind is JsonValueKind.True or JsonValueKind.False) keep = k.GetBoolean();
            if (root.TryGetProperty("expanded", out var e) && e.ValueKind is JsonValueKind.True or JsonValueKind.False) expanded = e.GetBoolean();
        }
        catch (JsonException) { }
        return new DropStackFile(items, keep, expanded);
    }
}

/// <summary>What is known of one item without opening it: whether it is a directory (a folder's size needs a walk) and its size.</summary>
public sealed record DropStackFacts(bool IsDirectory, long? Size);

/// <summary>
/// The Drop Stack: a card at the top of the sidebar that COLLECTS files from many folders — references only, nothing is moved by
/// collecting — and then moves, copies or drags them out together. The paths in the order they were collected, and the rules that
/// change them. A path is absolute and normalised (never link-resolved: what the user dragged is what the card shows); two items are
/// told apart by <see cref="Key"/> (case-insensitive, Unicode form C), so <c>C:\a\b\</c> and <c>c:\A\B</c> are one item.
/// Every change answers whether anything changed (so nothing is saved for nothing).
/// </summary>
public sealed class DropStack
{
    /// <summary>A stack holds this many items at most; what does not fit is left out and the card says so.</summary>
    public const int MaxItems = 10_000;

    private readonly List<string> paths = [];
    private readonly HashSet<string> keys = [];

    public DropStack(IEnumerable<string>? initial = null)
    {
        if (initial != null) Add(initial);
    }

    public IReadOnlyList<string> Paths => paths;
    public int Count => paths.Count;
    public bool IsEmpty => paths.Count == 0;

    /// <summary>The path as the stack keeps it, or null for something that is no absolute path (a relative one, a drive root).</summary>
    public static string? Clean(string? path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        var normal = PathUtil.Normalize(path);
        return PathUtil.RootOf(normal).Length == 0 || PathUtil.IsRoot(normal) ? null : normal;
    }

    /// <summary>What tells two spellings of one path apart.</summary>
    public static string Key(string path) => PathUtil.Normalize(path).Normalize(NormalizationForm.FormC).ToUpperInvariant();

    public bool Contains(string path) => keys.Contains(Key(path));

    /// <summary>
    /// The nearest folder ABOVE <paramref name="key"/> (a <see cref="Key"/> spelling, never the key itself) that is in
    /// <paramref name="set"/>, walking up one component at a time — a question about a whole stack costs its items times their depth.
    /// </summary>
    public static string? NearestAncestor(string key, IReadOnlySet<string> set)
    {
        if (set.Count == 0) return null;
        var end = key.Length;
        while (true)
        {
            var slash = end > 0 ? key.LastIndexOf('\\', end - 1) : -1;
            if (slash <= 0) return null;
            var parent = key[..slash];
            if (set.Contains(parent)) return parent;
            end = slash;
        }
    }

    /// <summary>The paths that are new to the stack (in order), and how many new ones did not fit.</summary>
    public sealed record Added(IReadOnlyList<string> Paths, int LeftOut);

    /// <summary>Appends <paramref name="candidates"/>; what is no absolute path, a drive root, or already there is skipped.</summary>
    public Added Add(IEnumerable<string> candidates)
    {
        var added = new List<string>();
        var leftOut = 0;
        foreach (var candidate in candidates)
        {
            if (Clean(candidate) is not { } path || keys.Contains(Key(path))) continue;
            if (paths.Count >= MaxItems)
            {
                leftOut++;
                continue;
            }
            keys.Add(Key(path));
            paths.Add(path);
            added.Add(path);
        }
        return new Added(added, leftOut);
    }

    /// <summary>Takes one item out. False when it is not in the stack.</summary>
    public bool Remove(string path) => Remove(new HashSet<string> { Key(path) });

    /// <summary>Takes every item whose <see cref="Key"/> is in <paramref name="dropped"/> out.</summary>
    public bool Remove(IReadOnlySet<string> dropped)
    {
        if (!keys.Overlaps(dropped)) return false;
        paths.RemoveAll(p => dropped.Contains(Key(p)));
        keys.ExceptWith(dropped);
        return true;
    }

    public bool Clear()
    {
        if (paths.Count == 0) return false;
        paths.Clear();
        keys.Clear();
        return true;
    }

    /// <summary>Items inside — or being — one of <paramref name="gone"/> (went to the Recycle Bin, or left with a folder that was moved away).</summary>
    public bool Forget(IEnumerable<string> gone)
    {
        if (paths.Count == 0) return false;
        var goneKeys = gone.Select(Clean).OfType<string>().Select(Key).ToHashSet();
        if (goneKeys.Count == 0) return false;
        var doomed = paths.Select(Key).Where(own => goneKeys.Contains(own) || NearestAncestor(own, goneKeys) != null).ToHashSet();
        return Remove(doomed);
    }

    /// <summary>
    /// Files went from → to (a move or a rename; everything under a moved folder goes with it). The innermost move wins, never a chain.
    /// Two items that end up in one place become one.
    /// </summary>
    public bool Rebase(IReadOnlyList<(string From, string To)> moves)
    {
        if (moves.Count == 0 || paths.Count == 0) return false;
        var table = new DropStackMoves.Table(moves);
        var moved = paths.Select(table.Rebase).ToList();
        if (moved.SequenceEqual(paths, StringComparer.Ordinal)) return false;
        paths.Clear();
        keys.Clear();
        Add(moved);
        return true;
    }

    /// <summary>Puts <paramref name="next"/> in place of the items (the stack after a transfer; cleaned like the constructor does).</summary>
    public bool Replace(IEnumerable<string> next)
    {
        var fresh = new DropStack(next);
        if (fresh.paths.SequenceEqual(paths, StringComparer.Ordinal)) return false;
        paths.Clear();
        keys.Clear();
        paths.AddRange(fresh.paths);
        keys.UnionWith(fresh.keys);
        return true;
    }

    /// <summary>The folders worth watching under the items (each once, in the order the items come), at most <paramref name="limit"/>.</summary>
    public IReadOnlyList<string> WatchedFolders(int limit)
    {
        var seen = new HashSet<string>();
        var folders = new List<string>();
        foreach (var path in paths)
        {
            var parent = PathUtil.Parent(path);
            if (!seen.Add(Key(parent))) continue;
            folders.Add(parent);
            if (folders.Count == limit) break;
        }
        return folders;
    }

    /// <summary>"Documents" for <c>C:\Users\me\Documents\a.txt</c> — the folder an item comes from; the drive for one in a drive's root.</summary>
    public static string SourceFolderName(string path)
    {
        var parent = PathUtil.Parent(path);
        return PathUtil.Name(parent);
    }
}

public static class DropStackMoves
{
    /// <summary>
    /// Where <paramref name="path"/> is after <paramref name="moves"/> (all made together). One move applies, never a chain: the
    /// innermost one that contains the path wins, and a name that merely starts the same is not inside.
    /// </summary>
    public static string Rebase(string path, IReadOnlyList<(string From, string To)> moves) => new Table(moves).Rebase(path);

    /// <summary>The moves looked up by where they came from: rebasing a path walks up its own components, never over every move.</summary>
    internal sealed class Table
    {
        private readonly Dictionary<string, string> to = [];
        private readonly HashSet<string> froms;

        public Table(IEnumerable<(string From, string To)> moves)
        {
            foreach (var (from, destination) in moves)
            {
                var f = PathUtil.Normalize(from);
                var d = PathUtil.Normalize(destination);
                if (f.Length == 0 || PathUtil.IsRoot(f) || PathUtil.Comparer.Equals(f, d)) continue;
                to[DropStack.Key(f)] = d;
            }
            froms = to.Keys.ToHashSet();
        }

        public string Rebase(string path)
        {
            if (to.Count == 0) return path;
            var normal = PathUtil.Normalize(path);
            var key = DropStack.Key(normal);
            // the path itself, then each folder above it: the first one that moved is the innermost move
            var from = to.ContainsKey(key) ? key : DropStack.NearestAncestor(key, froms);
            if (from == null || !to.TryGetValue(from, out var destination)) return path;
            var depth = PathUtil.Components(from).Count;
            var rest = PathUtil.Components(normal).Skip(depth);
            return rest.Aggregate(destination, PathUtil.Combine);
        }
    }
}

/// <summary>"4 items from 3 folders · 2.6 MB" — what the card says under its title.</summary>
public sealed class DropStackSummary
{
    public int Count { get; }
    /// <summary>How many different folders the items come from.</summary>
    public int Folders { get; }
    /// <summary>Bytes of the files whose size is known.</summary>
    public long Bytes { get; }
    public bool HasSizes { get; }
    /// <summary>A folder is in the stack: its size is not in <see cref="Bytes"/> (it would take a walk).</summary>
    public bool HasFolders { get; }

    public DropStackSummary(IReadOnlyList<string> paths, IReadOnlyDictionary<string, DropStackFacts> facts)
    {
        Count = paths.Count;
        var parents = new HashSet<string>();
        foreach (var path in paths)
        {
            parents.Add(DropStack.Key(PathUtil.Parent(path)));
            if (!facts.TryGetValue(path, out var known)) continue;
            if (known.IsDirectory) HasFolders = true;
            else if (known.Size is { } size)
            {
                Bytes += size;
                HasSizes = true;
            }
        }
        Folders = parents.Count;
    }

    public static string FolderCountText(int n) => n == 1 ? "1 folder" : $"{n} folders";

    public string Text => $"{Formatting.ItemCount(Count)} from {FolderCountText(Folders)}" + (HasSizes ? " · " + Formatting.FormatSize(Bytes) : "");

    /// <summary>The tooltip, when the total leaves something out.</summary>
    public string? Note => HasFolders ? "Folder sizes are not included." : null;
}

/// <summary>Telling an item that is gone from one that is only out of reach.</summary>
public static class DropStackCheck
{
    public enum Status
    {
        /// <summary>There (or cannot be told apart from there: an item the app may not look at is kept, never dropped on a guess).</summary>
        Present,
        /// <summary>Deleted, renamed or moved by somebody else.</summary>
        Missing,
        /// <summary>On a drive that is not connected: it looks deleted but is only away, so it stays, dimmed.</summary>
        Offline,
    }

    /// <summary>What the file system said when the item was looked at.</summary>
    public enum Problem { None, NotFound, Other }

    /// <summary>
    /// The root of the drive or share a path lives on (<c>E:\</c>, <c>\\server\share</c>); with a <paramref name="volumesDir"/> (tests)
    /// the folder directly inside it that holds the path stands for a drive.
    /// </summary>
    public static string? VolumeRoot(string path, string? volumesDir = null)
    {
        var normal = PathUtil.Normalize(path);
        if (volumesDir != null && (PathUtil.Same(normal, volumesDir) || PathUtil.IsInside(normal, volumesDir)))
        {
            var parts = PathUtil.Components(normal);
            var depth = PathUtil.Components(volumesDir).Count;
            return parts.Count > depth ? parts.Take(depth + 1).Aggregate(PathUtil.Combine) : null;
        }
        var root = PathUtil.RootOf(normal);
        return root.Length == 0 ? null : root;
    }

    /// <param name="volumeMounted">Is the drive the path is on there? (Only asked for a path that was not found.)</param>
    public static Status StatusOf(Problem problem, bool volumeMounted) => problem switch
    {
        Problem.None => Status.Present,
        Problem.NotFound => volumeMounted ? Status.Missing : Status.Offline,
        _ => Status.Present, // permission or I/O trouble: we cannot say it is gone
    };
}
