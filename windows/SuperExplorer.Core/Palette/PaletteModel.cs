namespace SuperExplorer.Core;

/// <summary>A command that can run right now.</summary>
/// <param name="Menu">The menu it lives in ("File", "View > Split"): shown beside it, and a word of the query may match it.</param>
/// <param name="Shortcut">Its shortcut as menus write it ("Ctrl+Shift+N"), "" for none.</param>
/// <param name="IsChecked">The menu line carries a check mark right now.</param>
public sealed record PaletteCommand(string Id, string Title, string Menu, string Shortcut = "", bool IsChecked = false);

/// <summary>A folder to go to: a favourite or a recently visited one.</summary>
/// <param name="Display">The path as shown ("~\Documents").</param>
public sealed record PaletteFolder(string Path, string Name, string Display, bool IsFavorite);

/// <summary>An open window tab.</summary>
public sealed record PaletteTab(string Id, string Title, string Display, bool IsCurrent);

public enum PaletteRowKind { Command, Folder, Tab }

/// <summary>The small word at the right of a row that has no shortcut.</summary>
public enum PaletteTag { None, Favorite, Recent, Current, Tab }

/// <param name="Id">The command's id, the folder's path or the tab's id.</param>
/// <param name="TitleMarks">Matched letters of the title, as text-element offsets (<see cref="FuzzyMatch.Ranges"/> makes ranges of them).</param>
public sealed record PaletteRow(
    PaletteRowKind Kind, string Id, string Title, IReadOnlyList<int> TitleMarks, string Hint, IReadOnlyList<int> HintMarks,
    string Shortcut = "", PaletteTag Tag = PaletteTag.None, bool IsChecked = false);

public enum PaletteSectionKind { RecentCommands, RecentFolders, Commands, Folders, Tabs }

public sealed record PaletteSection(PaletteSectionKind Kind, IReadOnlyList<PaletteRow> Rows);

/// <summary>What the command palette lists and in which order: pure functions of the query, the commands that can run right now, the folders and the open tabs.</summary>
public static class PaletteModel
{
    /// <summary>Rows shown per section.</summary>
    public static class Limit
    {
        public const int Commands = 8, Folders = 6, Tabs = 5, RecentCommands = 5, RecentFolders = 8;
    }

    /// <summary>A word that matches the second field (menu name, path) counts for half of one in the title.</summary>
    private const int SecondaryWeight = 2;
    /// <summary>The most recently used get up to this many points on top of how well they match.</summary>
    private const int RecencyBonus = 6;

    /// <param name="RecentCommands">Commands last run from the palette, most recent first.</param>
    /// <param name="RecentFolders">Folders last visited, most recent first.</param>
    /// <param name="CurrentPath">The active pane's folder (left out of the empty query's "Recent folders": it is where you are).</param>
    public sealed record Input(
        string Query, IReadOnlyList<PaletteCommand>? Commands = null, IReadOnlyList<PaletteFolder>? Folders = null,
        IReadOnlyList<PaletteTab>? Tabs = null, IReadOnlyList<string>? RecentCommands = null, IReadOnlyList<string>? RecentFolders = null,
        string CurrentPath = "");

    /// <summary>Without a query: the commands last run from the palette, then the folders last visited. With one: every command, folder and tab that matches, best first (the recently used get a small lift), limited per section.</summary>
    public static IReadOnlyList<PaletteSection> Sections(Input input) =>
        FuzzyMatch.Words(input.Query).Count == 0 ? Recent(input) : Found(input);

    public static IReadOnlyList<PaletteRow> Rows(IEnumerable<PaletteSection> sections) => sections.SelectMany(s => s.Rows).ToList();

    private static IReadOnlyList<PaletteSection> Recent(Input input)
    {
        var sections = new List<PaletteSection>();
        var byId = new Dictionary<string, PaletteCommand>();
        foreach (var command in input.Commands ?? []) byId.TryAdd(command.Id, command);
        var commands = (input.RecentCommands ?? []).Where(byId.ContainsKey).Select(id => byId[id]).Take(Limit.RecentCommands).ToList();
        if (commands.Count > 0) sections.Add(new PaletteSection(PaletteSectionKind.RecentCommands, commands.Select(c => Row(c)).ToList()));

        var byPath = new Dictionary<string, PaletteFolder>();
        foreach (var folder in input.Folders ?? []) byPath.TryAdd(PinnedFolders.Key(folder.Path), folder);
        var here = input.CurrentPath.Length == 0 ? "" : PinnedFolders.Key(input.CurrentPath);
        var folders = (input.RecentFolders ?? []).Select(PinnedFolders.Key).Where(k => k != here).Where(byPath.ContainsKey)
            .Select(k => byPath[k]).Take(Limit.RecentFolders).ToList();
        if (folders.Count > 0) sections.Add(new PaletteSection(PaletteSectionKind.RecentFolders, folders.Select(f => Row(f)).ToList()));
        return sections;
    }

    private static IReadOnlyList<PaletteSection> Found(Input input)
    {
        var words = FuzzyMatch.Words(input.Query).Select(NameFolding.Fold).ToList();
        var sections = new List<PaletteSection>();

        var commandRank = Rank(input.RecentCommands ?? []);
        var commands = Best(input.Commands ?? [], words, Limit.Commands, c => c.Title, c => c.Menu, c => commandRank.GetValueOrDefault(c.Id, -1));
        if (commands.Count > 0)
            sections.Add(new PaletteSection(PaletteSectionKind.Commands, commands.Select(s => Row(s.Item, s.TitleMarks, s.HintMarks)).ToList()));

        var folderRank = Rank((input.RecentFolders ?? []).Select(PinnedFolders.Key).ToList());
        var folders = Best(input.Folders ?? [], words, Limit.Folders, f => f.Name, f => f.Display,
            f => folderRank.GetValueOrDefault(PinnedFolders.Key(f.Path), -1));
        if (folders.Count > 0)
            sections.Add(new PaletteSection(PaletteSectionKind.Folders, folders.Select(s => Row(s.Item, s.TitleMarks, s.HintMarks)).ToList()));

        var tabs = Best(input.Tabs ?? [], words, Limit.Tabs, t => t.Title, t => t.Display, _ => -1);
        if (tabs.Count > 0)
            sections.Add(new PaletteSection(PaletteSectionKind.Tabs, tabs.Select(s => Row(s.Item, s.TitleMarks, s.HintMarks)).ToList()));
        return sections;
    }

    private static Dictionary<string, int> Rank(IReadOnlyList<string> list)
    {
        var rank = new Dictionary<string, int>();
        for (var i = 0; i < list.Count; i++) rank.TryAdd(list[i], i);
        return rank;
    }

    private sealed record Scored<T>(T Item, int Score, IReadOnlyList<int> TitleMarks, IReadOnlyList<int> HintMarks, int Order);

    /// <summary>
    /// Every word of the query must be in the title or the hint. The hint only answers to the start of one of its words, read on
    /// without gaps ("go" → the Go menu, "proj" → …\Projects): letters scattered through a menu name or a long path would match
    /// nearly anything.
    /// </summary>
    private static List<Scored<T>> Best<T>(
        IReadOnlyList<T> items, IReadOnlyList<string> words, int limit, Func<T, string> title, Func<T, string> hint, Func<T, int> recency)
    {
        var found = new List<Scored<T>>();
        for (var order = 0; order < items.Count; order++)
        {
            var item = items[order];
            var titleText = new FuzzyMatch.Candidate(title(item));
            var hintElements = FuzzyMatch.Elements(hint(item));
            var hintText = new FuzzyMatch.Candidate(hint(item));
            var score = 0;
            var titleMarks = new SortedSet<int>();
            var hintMarks = new SortedSet<int>();
            var all = true;
            foreach (var word in words)
            {
                var inTitle = titleText.Match(word);
                var inHint = hintText.Match(word);
                if (inHint != null && !StartsAWord(inHint.Indices, hintElements)) inHint = null;
                if (inTitle != null && inTitle.Score >= (inHint == null ? int.MinValue : inHint.Score / SecondaryWeight))
                {
                    score += inTitle.Score;
                    titleMarks.UnionWith(inTitle.Indices);
                }
                else if (inHint != null)
                {
                    score += inHint.Score / SecondaryWeight;
                    hintMarks.UnionWith(inHint.Indices);
                }
                else
                {
                    all = false;
                    break;
                }
            }
            if (!all) continue;
            var rank = recency(item);
            if (rank >= 0) score += Math.Max(0, RecencyBonus - rank);
            found.Add(new Scored<T>(item, score, [.. titleMarks], [.. hintMarks], order));
        }
        return found.OrderByDescending(s => s.Score).ThenBy(s => s.Order).Take(limit).ToList();
    }

    private static bool StartsAWord(IReadOnlyList<int> indices, IReadOnlyList<string> text)
    {
        if (indices.Count == 0 || !FuzzyMatch.IsWordStart(text, indices[0])) return false;
        for (var i = 0; i < indices.Count; i++)
            if (indices[i] != indices[0] + i) return false;
        return true;
    }

    private static PaletteRow Row(PaletteCommand c, IReadOnlyList<int>? titleMarks = null, IReadOnlyList<int>? hintMarks = null) =>
        new(PaletteRowKind.Command, c.Id, c.Title, titleMarks ?? [], c.Menu, hintMarks ?? [], c.Shortcut, PaletteTag.None, c.IsChecked);

    private static PaletteRow Row(PaletteFolder f, IReadOnlyList<int>? titleMarks = null, IReadOnlyList<int>? hintMarks = null) =>
        new(PaletteRowKind.Folder, f.Path, f.Name, titleMarks ?? [], f.Display, hintMarks ?? [], "", f.IsFavorite ? PaletteTag.Favorite : PaletteTag.Recent);

    private static PaletteRow Row(PaletteTab t, IReadOnlyList<int>? titleMarks = null, IReadOnlyList<int>? hintMarks = null) =>
        new(PaletteRowKind.Tab, t.Id, t.Title, titleMarks ?? [], t.Display, hintMarks ?? [], "", t.IsCurrent ? PaletteTag.Current : PaletteTag.Tab);

    // MARK: sources

    /// <summary>"C:\Users\me\Documents" as "~\Documents".</summary>
    public static string DisplayPath(string path, string home)
    {
        if (home.Length == 0) return path;
        if (PathUtil.Same(path, home)) return "~";
        var h = PathUtil.Normalize(home);
        var p = PathUtil.Normalize(path);
        if (!PathUtil.IsRoot(h) && PathUtil.IsInside(p, h)) return "~" + p[h.Length..];
        return path;
    }

    /// <summary>Favourites first (under their own names), then the recently visited folders; a folder that is both is listed once, as a favourite.</summary>
    public static IReadOnlyList<PaletteFolder> Folders(IEnumerable<(string Path, string Name)> favorites, IEnumerable<string> recent, string home)
    {
        var seen = new HashSet<string>();
        var list = new List<PaletteFolder>();
        foreach (var (path, name) in favorites)
            if (seen.Add(PinnedFolders.Key(path))) list.Add(new PaletteFolder(path, name, DisplayPath(path, home), true));
        foreach (var path in recent)
            if (seen.Add(PinnedFolders.Key(path))) list.Add(new PaletteFolder(path, PathUtil.Name(path), DisplayPath(path, home), false));
        return list;
    }
}
