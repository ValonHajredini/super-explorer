using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>
/// One folder the user pinned to the sidebar. <see cref="Path"/> is where it was last seen; <see cref="Id"/> (the volume's serial
/// number and the NTFS file id) is what finds it again after it was renamed or moved. Null where the disk has no lasting ids.
/// </summary>
public sealed record PinnedFolder(string Path, string? Label = null, string? Id = null)
{
    public string Key => PinnedFolders.Key(Path);
    /// <summary>The name the sidebar shows.</summary>
    public string Title => string.IsNullOrWhiteSpace(Label) ? PathUtil.Name(Path) : Label.Trim();
}

/// <summary>What looking for a pinned folder again found.</summary>
/// <param name="Path">Where it is now; null = it cannot be found (deleted, recycled, its disk is not there).</param>
/// <param name="Id">A fresh id to store; null = keep the old one.</param>
public sealed record PinResolution(string? Path, string? Id = null)
{
    public static readonly PinResolution Missing = new((string?)null);
}

/// <summary>
/// The rules of the sidebar's favourites: pinning at a position, removing, reordering, following moves. No file system, no UI.
/// Immutable: every change answers a new list.
/// </summary>
public sealed class PinnedFolders
{
    public static readonly PinnedFolders Empty = new([]);
    public IReadOnlyList<PinnedFolder> Items { get; }

    public PinnedFolders(IReadOnlyList<PinnedFolder> items) => Items = items;

    /// <summary>Case, trailing backslashes and Unicode form must not make one folder look like two.</summary>
    public static string Key(string path) => PathUtil.Normalize(path).Normalize(NormalizationForm.FormC).ToUpperInvariant();

    /// <summary>Anything inside a Recycle Bin. A pinned folder that goes there is gone.</summary>
    public static bool IsInRecycleBin(string path, string? testBin = null) =>
        PathUtil.Normalize(path).Split('\\').Any(p => p.Equals("$Recycle.Bin", StringComparison.OrdinalIgnoreCase)) ||
        (testBin != null && (PathUtil.Same(path, testBin) || PathUtil.IsInside(path, testBin)));

    /// <summary>
    /// What a new user starts with: the home folder first, then the folders pinned to Quick access; without any, Desktop, Documents
    /// and Downloads.
    /// </summary>
    public static PinnedFolders FirstRun(string home, IReadOnlyList<string> quickAccess, IReadOnlyList<FavoriteSpec> defaults)
    {
        var rest = quickAccess.Count > 0 ? quickAccess : defaults.Skip(1).Select(d => d.Path);
        return Empty.Add([home, .. rest]);
    }

    public bool Contains(string path)
    {
        var key = Key(path);
        return Items.Any(i => i.Key == key);
    }

    /// <summary>The paths of <paramref name="candidates"/> that are not pinned yet, first occurrence only, in their order.</summary>
    public IReadOnlyList<string> Unpinned(IEnumerable<string> candidates)
    {
        var seen = Items.Select(i => i.Key).ToHashSet();
        return candidates.Where(c => PathUtil.RootOf(c).Length > 0 && seen.Add(Key(c))).Select(PathUtil.Normalize).ToList();
    }

    /// <summary>Pins at <paramref name="slot"/> (0 = first; null = the end); pinned folders and repeats are skipped.</summary>
    public PinnedFolders Add(IEnumerable<string> paths, int? slot = null)
    {
        var fresh = Unpinned(paths);
        if (fresh.Count == 0) return this;
        var items = Items.ToList();
        items.InsertRange(Math.Clamp(slot ?? items.Count, 0, items.Count), fresh.Select(p => new PinnedFolder(p)));
        return new PinnedFolders(items);
    }

    public PinnedFolders Remove(string path)
    {
        var key = Key(path);
        return Contains(path) ? new PinnedFolders(Items.Where(i => i.Key != key).ToList()) : this;
    }

    /// <summary>Moves one pin before the one that is at <paramref name="slot"/> now (<c>Items.Count</c> = the end).</summary>
    public PinnedFolders Move(string path, int slot)
    {
        var key = Key(path);
        var from = Items.ToList().FindIndex(i => i.Key == key);
        if (from < 0) return this;
        var to = Math.Clamp(slot, 0, Items.Count);
        if (from < to) to--;
        if (to == from) return this;
        var items = Items.ToList();
        items.RemoveAt(from);
        items.Insert(to, Items[from]);
        return new PinnedFolders(items);
    }

    /// <summary>
    /// Folds what the look-up found back in: a folder that moved is pinned at its new path, a new id is kept, two pins that now name
    /// one folder become one (the first stays). <c>Missing</c> holds the keys of the pins that cannot be found.
    /// </summary>
    public (PinnedFolders Folders, IReadOnlySet<string> Missing, bool Changed) Applying(IReadOnlyDictionary<string, PinResolution> found)
    {
        var items = new List<PinnedFolder>();
        var missing = new HashSet<string>();
        var seen = new HashSet<string>();
        var changed = false;
        foreach (var item in Items)
        {
            var next = item;
            var gone = false;
            if (found.TryGetValue(item.Key, out var resolution))
            {
                if (resolution.Path == null) gone = true;
                else
                {
                    // the same folder spelled another way in case only was renamed: show the new spelling
                    if (PathUtil.Normalize(resolution.Path) != item.Path) next = next with { Path = PathUtil.Normalize(resolution.Path) };
                    if (resolution.Id != null && resolution.Id != item.Id) next = next with { Id = resolution.Id };
                }
            }
            if (!seen.Add(next.Key))
            {
                changed = true;
                continue;
            }
            changed |= next != item;
            if (gone) missing.Add(next.Key);
            items.Add(next);
        }
        return (changed ? new PinnedFolders(items) : this, missing, changed);
    }

    // MARK: the file

    private sealed record Stored(List<PinnedFolder?>? Items);
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web) { WriteIndented = true };

    public string ToJson() => JsonSerializer.Serialize(
        new { items = Items.Select(i => new { path = i.Path, label = i.Label, id = i.Id }) }, Json);

    /// <summary>
    /// The saved list, cleaned (absolute paths only, no duplicates), or null when nothing usable was saved. An empty list IS an
    /// answer: somebody removed every favourite.
    /// </summary>
    public static PinnedFolders? FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            if (JsonSerializer.Deserialize<Stored>(json, Json)?.Items is not { } stored) return null;
            var seen = new HashSet<string>();
            var items = new List<PinnedFolder>();
            foreach (var item in stored)
            {
                if (item?.Path is not { Length: > 0 } path || PathUtil.RootOf(path).Length == 0) continue;
                var clean = item with { Path = PathUtil.Normalize(path) };
                if (seen.Add(clean.Key)) items.Add(clean);
            }
            return new PinnedFolders(items);
        }
        catch (JsonException) { return null; }
    }
}

/// <summary>Finds a pinned folder again. The disk is asked through the three functions, so the order of the questions is testable.</summary>
public static class PinResolver
{
    /// <param name="idOf">The id of the folder at a path; null = no folder there, or a disk without lasting ids.</param>
    /// <param name="pathOf">Where the folder with this id is now; null = nowhere.</param>
    public static PinResolution Resolve(
        PinnedFolder pin, Func<string, bool> isFolder, Func<string, string?> idOf, Func<string, string, string?> pathOf,
        Func<string, bool> isRecycled)
    {
        var there = isFolder(pin.Path) && !isRecycled(pin.Path);
        var id = there ? idOf(pin.Path) : null;
        // the id answers before the path: another folder may have taken the name
        if (pin.Id != null && id != pin.Id && pathOf(pin.Id, pin.Path) is { } moved && !isRecycled(moved) && isFolder(moved))
            return new PinResolution(moved);
        // still at its place (or the one the id stood for is gone, and a folder of the same name is what the user means)
        if (there) return new PinResolution(pin.Path, id);
        return PinResolution.Missing;
    }
}

/// <summary>Which folders "Add to Sidebar" means.</summary>
public static class PinTargets
{
    /// <summary>
    /// The selected folders; with nothing selected, the folder the pane shows. Empty when files are selected too.
    /// </summary>
    public static IReadOnlyList<string> Folders(IReadOnlyList<FileEntry> selection, string current)
    {
        if (selection.Count == 0) return [current];
        var folders = selection.Where(e => e.IsDirectory).Select(e => e.Path).ToList();
        return folders.Count == selection.Count ? folders : [];
    }
}
