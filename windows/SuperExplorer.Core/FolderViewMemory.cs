using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>
/// "This folder is shown as icons / details", remembered per folder, as settings <c>settings\folder-views.json</c>. The oldest
/// entries go first past <see cref="Capacity"/>. Paths are told apart without regard to case.
/// </summary>
public sealed class FolderViewMemory
{
    public const int Capacity = 2000;

    private sealed record Entry(string Path, string Mode);

    private readonly LinkedList<Entry> order = new(); // oldest first
    private readonly Dictionary<string, LinkedListNode<Entry>> byPath = new(PathUtil.Comparer);

    public int Count => byPath.Count;

    public string? ModeFor(string folder) => byPath.GetValueOrDefault(PathUtil.Normalize(folder))?.Value.Mode;

    public void Remember(string mode, string folder)
    {
        var key = PathUtil.Normalize(folder);
        if (byPath.Remove(key, out var old)) order.Remove(old);
        byPath[key] = order.AddLast(new Entry(key, mode));
        while (byPath.Count > Capacity && order.First is { } first)
        {
            byPath.Remove(first.Value.Path);
            order.RemoveFirst();
        }
    }

    /// <summary>Folders moved or renamed (and the folders inside them): their view choice goes with them. True when something changed.</summary>
    public bool Rebase(IReadOnlyList<PathMove> moves)
    {
        var moved = order.Select(e => (Old: e, Path: PathRebase.Rebase(e.Path, moves))).ToList();
        if (moved.All(m => string.Equals(m.Old.Path, PathUtil.Normalize(m.Path), StringComparison.Ordinal))) return false;
        order.Clear();
        byPath.Clear();
        foreach (var (old, path) in moved) // oldest first, so the order is kept
        {
            var key = PathUtil.Normalize(path);
            if (byPath.Remove(key, out var clash)) order.Remove(clash); // two folders became one: the newer wins
            byPath[key] = order.AddLast(new Entry(key, old.Mode));
        }
        return true;
    }

    public string ToJson() => JsonSerializer.Serialize(order.ToList());

    /// <summary>Read leniently: a damaged file is an empty one.</summary>
    public static FolderViewMemory FromJson(string? json)
    {
        var memory = new FolderViewMemory();
        if (string.IsNullOrWhiteSpace(json)) return memory;
        try
        {
            foreach (var entry in JsonSerializer.Deserialize<List<Entry?>>(json) ?? [])
                if (!string.IsNullOrEmpty(entry?.Path) && !string.IsNullOrEmpty(entry.Mode)) memory.Remember(entry.Mode, entry.Path);
        }
        catch (JsonException) { }
        catch (ArgumentException) { } // not a path
        return memory;
    }
}

/// <summary>
/// Which view a pane shows as it moves between folders: arriving in a folder shows its remembered view; choosing another view while
/// in a folder remembers it for that folder. A folder nobody chose a view for keeps the view the pane already has.
/// </summary>
public sealed class FolderViewTracker(FolderViewMemory memory)
{
    private readonly Dictionary<PaneId, (string Folder, string Mode)> seen = [];

    /// <summary>
    /// Call on every change of a pane. Returns the view the pane should show now; <paramref name="remembered"/> says the memory
    /// changed (save it).
    /// </summary>
    public string Changed(PaneId pane, string folder, string mode, out bool remembered)
    {
        remembered = false;
        if (seen.TryGetValue(pane, out var last) && PathUtil.Comparer.Equals(last.Folder, folder))
        {
            if (last.Mode != mode)
            {
                memory.Remember(mode, folder);
                remembered = true;
                seen[pane] = (folder, mode);
            }
            return mode;
        }
        var shown = memory.ModeFor(folder) ?? mode;
        seen[pane] = (folder, shown);
        return shown;
    }
}
