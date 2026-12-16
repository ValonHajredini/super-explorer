using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>The colour of a group's dot: the seven Finder tag colours.</summary>
public enum GroupColor { Red, Orange, Yellow, Green, Blue, Purple, Gray }

public static class GroupColors
{
    /// <summary>The order new groups pick their colour in: the first one the folder does not use yet.</summary>
    public static readonly IReadOnlyList<GroupColor> PickOrder =
        [GroupColor.Blue, GroupColor.Orange, GroupColor.Green, GroupColor.Purple, GroupColor.Red, GroupColor.Yellow, GroupColor.Gray];

    public static string Title(GroupColor color) => color.ToString();
}

/// <summary>One folder of a group: where it is, and its NTFS file id (<c>serial:id</c>) that finds it again after a rename or move. Null where the disk has no lasting ids.</summary>
public sealed record GroupFolder(string Path, string? Id = null);

/// <summary>A named, coloured set of folders shown as one tile above the list of <see cref="Parent"/>. Nothing moves on disk.</summary>
public sealed class FolderGroup(string id, string name, GroupColor color, string parent)
{
    public string Id { get; set; } = id;
    public string Name { get; set; } = name;
    public GroupColor Color { get; set; } = color;
    /// <summary>The folder the group lives in: its tile shows above that folder's list and its folders are hidden there.</summary>
    public string Parent { get; set; } = GroupBook.Clean(parent);
    public List<GroupFolder> Folders { get; set; } = [];
    /// <summary>Listed in the sidebar's Groups section.</summary>
    public bool ShowInSidebar { get; set; } = true;

    public IEnumerable<string> Paths => Folders.Select(f => f.Path);

    public FolderGroup Clone() => new(Id, Name, Color, Parent) { Folders = [.. Folders], ShowInSidebar = ShowInSidebar };

    public bool SameAs(FolderGroup other) =>
        Id == other.Id && Name == other.Name && Color == other.Color && Parent == other.Parent && ShowInSidebar == other.ShowInSidebar
        && Folders.SequenceEqual(other.Folders);
}

/// <summary>What looking for one folder again found.</summary>
public abstract record GroupFolderResolution
{
    /// <summary>It is at <see cref="Path"/> now (maybe renamed or moved); <see cref="Id"/> is a fresh id to keep (null = keep the old one).</summary>
    public sealed record Found(string Path, string? Id = null) : GroupFolderResolution;
    /// <summary>Deleted or in the Recycle Bin: the group lets go of it.</summary>
    public sealed record Gone : GroupFolderResolution;
    /// <summary>Cannot tell (its drive is not there, no permission): the group keeps it and shows itself "away".</summary>
    public sealed record Unreachable : GroupFolderResolution;

    public static readonly GroupFolderResolution GoneValue = new Gone();
    public static readonly GroupFolderResolution UnreachableValue = new Unreachable();
}

/// <summary>What one look-up pass found: where each folder is (keyed by <see cref="GroupBook.Key"/>), and which group parents are not folders any more.</summary>
public sealed class GroupLookup
{
    public Dictionary<string, GroupFolderResolution> Folders { get; } = [];
    public HashSet<string> MissingParents { get; } = [];
}

/// <summary>All the groups and the rules that change them. Every change says whether anything changed, so nothing is saved for nothing.</summary>
public sealed class GroupBook
{
    public const string DefaultName = "New group";

    private readonly List<FolderGroup> groups = [];

    public GroupBook() { }

    public IReadOnlyList<FolderGroup> Groups => groups;

    public GroupBook Clone()
    {
        var copy = new GroupBook();
        copy.groups.AddRange(groups.Select(g => g.Clone()));
        return copy;
    }

    public bool SameAs(GroupBook other) =>
        groups.Count == other.groups.Count && groups.Zip(other.groups).All(p => p.First.SameAs(p.Second));

    // MARK: asking

    /// <summary>The same place spelled two ways is one key.</summary>
    public static string Key(string path) => PinnedFolders.Key(path);

    /// <summary>A path as the book keeps it: normalised when absolute; anything else is left as it is.</summary>
    public static string Clean(string path) => PathUtil.RootOf(path).Length > 0 ? PathUtil.Normalize(path) : path;

    public FolderGroup? Group(string id) => groups.FirstOrDefault(g => g.Id == id);

    public IReadOnlyList<FolderGroup> GroupsIn(string parent)
    {
        var key = Key(parent);
        return groups.Where(g => Key(g.Parent) == key).ToList();
    }

    /// <summary>The keys of the folders that sit in a group of <paramref name="parent"/>: they are not listed there.</summary>
    public HashSet<string> HiddenKeys(string parent) =>
        GroupsIn(parent).SelectMany(g => g.Folders.Select(f => Key(f.Path))).ToHashSet();

    /// <summary>Which folders are hidden in which folder. A rename, a colour or a fresh id leaves it alone.</summary>
    public string HidingSignature() => string.Join('\n', groups
        .SelectMany(g => g.Folders.Select(f => Key(g.Parent) + "|" + Key(f.Path))).OrderBy(s => s, StringComparer.Ordinal));

    public FolderGroup? Holding(string path)
    {
        var key = Key(path);
        return groups.FirstOrDefault(g => g.Folders.Any(f => Key(f.Path) == key));
    }

    /// <summary>The colour a new group in <paramref name="parent"/> starts with: the first one not used there yet.</summary>
    public GroupColor SuggestedColor(string parent)
    {
        var used = GroupsIn(parent).Select(g => g.Color).ToHashSet();
        foreach (var color in GroupColors.PickOrder)
            if (!used.Contains(color)) return color;
        return GroupColors.PickOrder[groups.Count % GroupColors.PickOrder.Count];
    }

    /// <summary>"New group", then "New group 2", "New group 3"… — free among the groups of <paramref name="parent"/>.</summary>
    public string UniqueName(string parent, string baseName = DefaultName)
    {
        var taken = GroupsIn(parent).Select(g => g.Name.ToLowerInvariant()).ToHashSet();
        if (!taken.Contains(baseName.ToLowerInvariant())) return baseName;
        var n = 2;
        while (taken.Contains($"{baseName} {n}".ToLowerInvariant())) n++;
        return $"{baseName} {n}";
    }

    // MARK: changing

    /// <summary>Makes a group. A blank name becomes "New group". The folders leave any group that held them.</summary>
    public FolderGroup Create(string id, string name, GroupColor color, string parent, IEnumerable<string> folders)
    {
        var trimmed = name.Trim();
        var made = new FolderGroup(id, trimmed.Length == 0 ? UniqueName(parent) : trimmed, color, parent);
        groups.Add(made);
        AddFolders(id, folders.Select(f => new GroupFolder(Clean(f))));
        return made;
    }

    /// <summary>Renames; a blank name is ignored. True when the name changed.</summary>
    public bool Rename(string id, string name)
    {
        var trimmed = name.Trim();
        if (trimmed.Length == 0 || Group(id) is not { } group || group.Name == trimmed) return false;
        group.Name = trimmed;
        return true;
    }

    public bool Recolor(string id, GroupColor color)
    {
        if (Group(id) is not { } group || group.Color == color) return false;
        group.Color = color;
        return true;
    }

    public bool SetShowInSidebar(string id, bool show)
    {
        if (Group(id) is not { } group || group.ShowInSidebar == show) return false;
        group.ShowInSidebar = show;
        return true;
    }

    /// <summary>Puts folders in a group and takes them out of every other. Returns the paths that were not in this group yet.</summary>
    public IReadOnlyList<string> AddFolders(string id, IEnumerable<GroupFolder> folders)
    {
        if (Group(id) is not { } target) return [];
        var list = folders.Select(f => f with { Path = Clean(f.Path) }).ToList();
        var adding = list.Select(f => Key(f.Path)).ToHashSet();
        foreach (var other in groups.Where(g => g != target)) other.Folders.RemoveAll(f => adding.Contains(Key(f.Path)));
        var held = target.Folders.Select(f => Key(f.Path)).ToHashSet();
        var added = new List<string>();
        foreach (var folder in list)
            if (held.Add(Key(folder.Path)))
            {
                target.Folders.Add(folder);
                added.Add(folder.Path);
            }
        return added;
    }

    public bool RemoveFolder(string id, string path)
    {
        if (Group(id) is not { } group) return false;
        var key = Key(path);
        return group.Folders.RemoveAll(f => Key(f.Path) == key) > 0;
    }

    public bool Ungroup(string id) => groups.RemoveAll(g => g.Id == id) > 0;

    /// <summary>
    /// Follows a move or rename: every path a group keeps — its folders and the folder it lives in — goes through
    /// <paramref name="rebase"/>. A folder that lands where another one of the group already is is held once.
    /// </summary>
    public bool Rebase(Func<string, string> rebase)
    {
        var changed = false;
        foreach (var group in groups)
        {
            var parent = Clean(rebase(group.Parent));
            if (parent != group.Parent)
            {
                group.Parent = parent;
                changed = true;
            }
            var seen = new HashSet<string>();
            var folders = new List<GroupFolder>();
            foreach (var folder in group.Folders)
            {
                var moved = Clean(rebase(folder.Path));
                var next = moved != folder.Path ? folder with { Path = moved } : folder;
                changed |= moved != folder.Path;
                if (seen.Add(Key(next.Path))) folders.Add(next);
                else changed = true;
            }
            group.Folders = folders;
        }
        return changed;
    }

    /// <summary>
    /// Folders went to the Recycle Bin (or are deleted): a group lets go of those at or inside them, one that lived in a gone folder
    /// goes with it, and a group that lost its last folder this way goes too — a group the user emptied himself stays.
    /// </summary>
    public bool Forget(IEnumerable<string> trashed)
    {
        var gone = trashed.Select(Key).ToList();
        if (gone.Count == 0) return false;
        bool IsGone(string path)
        {
            var key = Key(path);
            return gone.Any(g => key == g || key.StartsWith(g.TrimEnd('\\') + "\\", StringComparison.Ordinal));
        }
        var before = Clone();
        var kept = new List<FolderGroup>();
        foreach (var group in groups)
        {
            if (IsGone(group.Parent)) continue;
            var held = group.Folders.Count;
            group.Folders.RemoveAll(f => IsGone(f.Path));
            if (held > 0 && group.Folders.Count == 0) continue;
            kept.Add(group);
        }
        groups.Clear();
        groups.AddRange(kept);
        return !SameAs(before);
    }

    /// <summary>
    /// Folds in what a look-up found: moved folders get their new path (and a fresh id), gone ones leave their group like
    /// <see cref="Forget"/>; a group whose own folder is gone moves to where most of its folders are now.
    /// </summary>
    public bool Apply(GroupLookup lookup)
    {
        var changed = false;
        if (lookup.MissingParents.Count > 0)
        {
            foreach (var group in groups.Where(g => lookup.MissingParents.Contains(Key(g.Parent))))
            {
                var votes = new Dictionary<string, int>();
                var order = new List<string>();
                foreach (var folder in group.Folders)
                {
                    if (!lookup.Folders.TryGetValue(Key(folder.Path), out var r) || r is not GroupFolderResolution.Found found) continue;
                    var parent = PathUtil.Parent(found.Path);
                    if (!votes.ContainsKey(parent)) order.Add(parent);
                    votes[parent] = votes.GetValueOrDefault(parent) + 1;
                }
                if (order.Count == 0) continue;
                var best = order.Aggregate((a, b) => votes[b] > votes[a] ? b : a);
                if (Key(best) == Key(group.Parent)) continue;
                group.Parent = Clean(best);
                changed = true;
            }
        }
        if (lookup.Folders.Count == 0) return changed;
        var goneKeys = new HashSet<string>();
        foreach (var group in groups)
            for (var i = 0; i < group.Folders.Count; i++)
            {
                var folder = group.Folders[i];
                if (!lookup.Folders.TryGetValue(Key(folder.Path), out var resolution)) continue;
                switch (resolution)
                {
                    case GroupFolderResolution.Found found:
                        var moved = Clean(found.Path);
                        var next = folder;
                        if (Key(moved) != Key(folder.Path)) next = next with { Path = moved };
                        else if (moved != folder.Path) next = next with { Path = moved }; // a rename of case only
                        if (found.Id != null && found.Id != folder.Id) next = next with { Id = found.Id };
                        if (next != folder)
                        {
                            group.Folders[i] = next;
                            changed = true;
                        }
                        break;
                    case GroupFolderResolution.Gone:
                        goneKeys.Add(Key(folder.Path));
                        break;
                }
            }
        // a folder that now sits twice in the book (two look-ups ended at one place) is held once
        var seen = new HashSet<string>();
        foreach (var group in groups)
            changed |= group.Folders.RemoveAll(f => !seen.Add(Key(f.Path))) > 0;
        if (goneKeys.Count > 0)
        {
            var before = Clone();
            var kept = new List<FolderGroup>();
            foreach (var group in groups)
            {
                var held = group.Folders.Count;
                group.Folders.RemoveAll(f => goneKeys.Contains(Key(f.Path)));
                if (held > 0 && group.Folders.Count == 0) continue;
                kept.Add(group);
            }
            groups.Clear();
            groups.AddRange(kept);
            changed |= !SameAs(before);
        }
        return changed;
    }

    // MARK: the file

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web) { WriteIndented = true };

    public string ToJson() => JsonSerializer.Serialize(new
    {
        version = 1,
        groups = groups.Select(g => new
        {
            id = g.Id, name = g.Name, color = g.Color.ToString().ToLowerInvariant(), parent = g.Parent, showInSidebar = g.ShowInSidebar,
            folders = g.Folders.Select(f => new { path = f.Path, id = f.Id }),
        }),
    }, Json);

    /// <summary>
    /// The saved groups, cleaned: unique ids, an absolute parent, a name, every folder once and in one group only. One damaged group
    /// never costs the others; an unknown colour is blue, a missing flag means "listed". Null text gives an empty book.
    /// </summary>
    public static GroupBook FromJson(string? json)
    {
        var book = new GroupBook();
        if (string.IsNullOrWhiteSpace(json)) return book;
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("groups", out var list) || list.ValueKind != JsonValueKind.Array) return book;
            var ids = new HashSet<string>();
            var taken = new HashSet<string>();
            foreach (var item in list.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                var id = Text(item, "id");
                var parent = Text(item, "parent");
                if (string.IsNullOrEmpty(id) || parent == null || PathUtil.RootOf(parent).Length == 0 || !ids.Add(id)) continue;
                var name = (Text(item, "name") ?? "").Trim();
                var color = Enum.TryParse<GroupColor>(Text(item, "color"), ignoreCase: true, out var c) ? c : GroupColor.Blue;
                var group = new FolderGroup(id, name.Length == 0 ? DefaultName : name, color, parent)
                {
                    ShowInSidebar = !(item.TryGetProperty("showInSidebar", out var show) && show.ValueKind == JsonValueKind.False),
                };
                if (item.TryGetProperty("folders", out var folders) && folders.ValueKind == JsonValueKind.Array)
                    foreach (var f in folders.EnumerateArray())
                    {
                        var path = f.ValueKind == JsonValueKind.Object ? Text(f, "path") : null;
                        if (path == null || PathUtil.RootOf(path).Length == 0) continue;
                        var folder = new GroupFolder(Clean(path), Text(f, "id"));
                        if (taken.Add(Key(folder.Path))) group.Folders.Add(folder);
                    }
                book.groups.Add(group);
            }
        }
        catch (JsonException) { }
        return book;
    }

    private static string? Text(JsonElement element, string name) =>
        element.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
}

/// <summary>"A folder was renamed or moved: everything at or under it is now at or under its new place", for the paths a group keeps.</summary>
public static class GroupMoves
{
    /// <summary>Where <paramref name="path"/> is after <paramref name="moves"/> (all made together). The innermost move that contains the path wins; a name that merely starts the same is not inside.</summary>
    public static string Rebase(string path, IEnumerable<PathMove> moves)
    {
        var p = PathUtil.Normalize(path);
        PathMove? best = null;
        foreach (var move in moves)
        {
            var from = PathUtil.Normalize(move.From);
            var to = PathUtil.Normalize(move.To);
            if (PathUtil.IsRoot(from) || PathUtil.Same(from, to)) continue;
            if (!PathUtil.Same(p, from) && !PathUtil.IsInside(p, from)) continue;
            if (best == null || from.Length > PathUtil.Normalize(best.From).Length) best = new PathMove(from, to);
        }
        if (best == null) return path;
        var rest = PathUtil.Components(p).Skip(PathUtil.Components(best.From).Count);
        return rest.Aggregate(PathUtil.Normalize(best.To), PathUtil.Combine);
    }
}

public static class GroupText
{
    public static string FolderCount(int n) => n switch { 0 => "No folders", 1 => "1 folder", _ => $"{n} folders" };
    public static string ItemCount(int n) => n == 1 ? "1 item" : $"{n} items";

    public static string NewGroupTitle(int folders) => folders switch
    {
        <= 0 => "New group with selection",
        1 => "New group with selection (1 item)",
        _ => $"New group with selection ({folders} items)",
    };
}

public static class GroupViews
{
    /// <summary>The views whose list is narrowed by the groups (a column view, later, shows every folder: a column is where you walk into one).</summary>
    public static bool HidesHeldFolders(string viewMode) => viewMode is "list" or "icon" or "gallery";
}

/// <summary>Finds a group's folder again. The disk is asked through functions, so the order of the questions is testable.</summary>
public static class GroupResolver
{
    public enum Probe { Folder, Missing, Unknown }

    /// <param name="probe">Is there a folder at this path? Unknown = it cannot be asked (no permission, a drive that is not there).</param>
    /// <param name="idOf">The id of the folder at a path; null = no ids on that disk.</param>
    /// <param name="pathOf">Where the folder with this id is now, on the drive of the path given; null = nowhere.</param>
    public static GroupFolderResolution Resolve(
        GroupFolder folder, Func<string, Probe> probe, Func<string, string?> idOf, Func<string, string, string?> pathOf,
        Func<string, bool> isRecycled)
    {
        var there = probe(folder.Path) == Probe.Folder && !isRecycled(folder.Path);
        var id = there ? idOf(folder.Path) : null;
        // the id answers before the path: another folder may have taken the name
        if (folder.Id != null && (!there || (id != null && id != folder.Id)))
        {
            if (pathOf(folder.Id, folder.Path) is { } moved)
            {
                if (isRecycled(moved) || probe(moved) != Probe.Folder) return GroupFolderResolution.GoneValue;
                return new GroupFolderResolution.Found(moved, idOf(moved));
            }
            if (there && id != null) return GroupFolderResolution.GoneValue; // a stranger has the name; ours is nowhere
        }
        if (there) return new GroupFolderResolution.Found(folder.Path, id);
        return IsGoneForSure(folder.Path, probe) ? GroupFolderResolution.GoneValue : GroupFolderResolution.UnreachableValue;
    }

    /// <summary>Gone only when the nearest place above that can be asked says so; a place that cannot be asked, or no place at all (a drive that is not there), is "unreachable".</summary>
    public static bool IsGoneForSure(string path, Func<string, Probe> probe)
    {
        var place = PathUtil.Normalize(path);
        while (true)
        {
            var answer = probe(place);
            if (answer == Probe.Unknown) return false;
            if (answer == Probe.Folder) return true;
            if (PathUtil.IsRoot(place) || PathUtil.Parent(place) is not { Length: > 0 } up || PathUtil.Same(up, place)) return false;
            place = up;
        }
    }

    /// <summary>Every folder of the book, keyed by <see cref="GroupBook.Key"/>, and which parents are not folders.</summary>
    public static GroupLookup LookUp(
        IEnumerable<FolderGroup> groups, Func<string, Probe> probe, Func<string, string?> idOf, Func<string, string, string?> pathOf,
        Func<string, bool> isRecycled)
    {
        var lookup = new GroupLookup();
        foreach (var group in groups)
        {
            foreach (var folder in group.Folders)
                lookup.Folders[GroupBook.Key(folder.Path)] = Resolve(folder, probe, idOf, pathOf, isRecycled);
            if (probe(group.Parent) == Probe.Missing) lookup.MissingParents.Add(GroupBook.Key(group.Parent));
        }
        return lookup;
    }
}
