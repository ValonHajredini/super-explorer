using System.Text.Json;
using System.Text.Json.Nodes;

namespace SuperExplorer.Core;

// The session: every window and tab as it was, so the next launch can put them back (the Mac's Session.swift). Plain values,
// kept in <user data>\settings\session.json. Pure but for SessionFile, so the shape, the caps and the "folder that vanished"
// rules are unit-tested.
//
// A file from another version: decoding asks only for what a window cannot come back without (a window's frame and tabs, a tab's
// panes, a pane's path). Anything else that is missing, or has a shape this build does not know, takes its default.

public sealed record SessionPane(
    string Path, IReadOnlyList<string> History, int HistoryIndex, IReadOnlyList<string> Selection, string? Anchor,
    string ViewMode, SortSpec Sort, bool ShowHidden);

/// <summary>The divider shares come after the panes so a file from before split panes (none) reads as 50 / 50.</summary>
public sealed record SessionTab(string Layout, int ActivePane, IReadOnlyList<SessionPane> Panes, double SplitCol = 0.5, double SplitRow = 0.5);

/// <summary><see cref="Frame"/> is the one the window has while not maximised.</summary>
public sealed record SessionWindow(WindowFrame Frame, bool IsMaximized, int SelectedTab, IReadOnlyList<SessionTab> Tabs)
{
    /// <summary>The selected tab's index, always valid for <see cref="Tabs"/>.</summary>
    public int ValidSelectedTab => Math.Clamp(SelectedTab, 0, Math.Max(0, Tabs.Count - 1));
}

/// <param name="Windows">Back to front: the last one was the frontmost.</param>
public sealed record SessionSnapshot(IReadOnlyList<SessionWindow> Windows, int Version = SessionSnapshot.CurrentVersion)
{
    public const int CurrentVersion = 1;
    public const int MaxWindows = 32;
    public const int MaxTabsPerWindow = 128;
    public const int MaxPanesPerTab = 4;
    public const int HistoryReach = 50;
    public const int SelectionLimit = 500;

    /// <summary>What can be restored: a newer format, or a window without tabs, yields nothing; a damaged file cannot open hundreds.</summary>
    public IReadOnlyList<SessionWindow> RestorableWindows => Version != CurrentVersion ? [] : Windows
        .Where(w => w.Tabs.Count > 0).TakeLast(MaxWindows)
        .Select(w => w.Tabs.Count <= MaxTabsPerWindow ? w : w with
        {
            Tabs = w.Tabs.Take(MaxTabsPerWindow).ToList(),
            SelectedTab = Math.Min(w.SelectedTab, MaxTabsPerWindow - 1),
        })
        .ToList();

    // MARK: JSON

    public string ToJson() => new JsonObject
    {
        ["version"] = Version,
        ["windows"] = Array(Windows, w => new JsonObject
        {
            ["frame"] = new JsonObject { ["x"] = w.Frame.X, ["y"] = w.Frame.Y, ["width"] = w.Frame.Width, ["height"] = w.Frame.Height },
            ["isMaximized"] = w.IsMaximized,
            ["selectedTab"] = w.SelectedTab,
            ["tabs"] = Array(w.Tabs, t => new JsonObject
            {
                ["layout"] = t.Layout,
                ["activePane"] = t.ActivePane,
                ["splitCol"] = t.SplitCol,
                ["splitRow"] = t.SplitRow,
                ["panes"] = Array(t.Panes, p => new JsonObject
                {
                    ["path"] = p.Path,
                    ["history"] = Array(p.History, h => JsonValue.Create(h)),
                    ["historyIndex"] = p.HistoryIndex,
                    ["selection"] = Array(p.Selection, s => JsonValue.Create(s)),
                    ["anchor"] = p.Anchor,
                    ["viewMode"] = p.ViewMode,
                    ["sort"] = new JsonObject { ["key"] = p.Sort.Key.ToString(), ["ascending"] = p.Sort.Ascending },
                    ["showHidden"] = p.ShowHidden,
                }),
            }),
        }),
    }.ToJsonString();

    private static JsonArray Array<T>(IEnumerable<T> items, Func<T, JsonNode?> write) => new(items.Select(write).ToArray());

    /// <summary>Null = the file is damaged (the app then opens its normal first window).</summary>
    public static SessionSnapshot? FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (Int(root, "version") is not { } version || Items(root, "windows") is not { } windows) return null;
            var read = new List<SessionWindow>();
            foreach (var window in windows)
                if (ReadWindow(window) is { } made) read.Add(made);
                else return null;
            return new SessionSnapshot(read, version);
        }
        catch (JsonException) { return null; }
    }

    private static SessionWindow? ReadWindow(JsonElement window)
    {
        if (Member(window, "frame") is not { } frame || Items(window, "tabs") is not { } tabs) return null;
        if (Number(frame, "x") is not { } x || Number(frame, "y") is not { } y
            || Number(frame, "width") is not { } width || Number(frame, "height") is not { } height) return null;
        var read = new List<SessionTab>();
        foreach (var tab in tabs)
        {
            if (Items(tab, "panes") is not { } panes) return null;
            var made = new List<SessionPane>();
            foreach (var pane in panes)
                if (ReadPane(pane) is { } one) made.Add(one);
                else return null;
            read.Add(new SessionTab(Text(tab, "layout") ?? "single", Int(tab, "activePane") ?? 0, made, Number(tab, "splitCol") ?? 0.5, Number(tab, "splitRow") ?? 0.5));
        }
        return new SessionWindow(new WindowFrame(x, y, width, height), Bool(window, "isMaximized"), Int(window, "selectedTab") ?? 0, read);
    }

    private static SessionPane? ReadPane(JsonElement pane)
    {
        if (Text(pane, "path") is not { Length: > 0 } path) return null;
        var history = Strings(pane, "history");
        var sort = SortSpec.Default;
        if (Member(pane, "sort") is { } s && Text(s, "key") is { } name && Enum.TryParse<SortKey>(name, out var key) && Enum.IsDefined(key))
            sort = new SortSpec(key, Member(s, "ascending")?.ValueKind != JsonValueKind.False);
        return new SessionPane(
            path, history ?? [path], history == null ? 0 : Int(pane, "historyIndex") ?? 0, Strings(pane, "selection") ?? [],
            Text(pane, "anchor"), Text(pane, "viewMode") ?? "list", sort, Bool(pane, "showHidden"));
    }

    private static JsonElement? Member(JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var found) ? found : null;

    private static IEnumerable<JsonElement>? Items(JsonElement element, string name) =>
        Member(element, name) is { ValueKind: JsonValueKind.Array } array ? array.EnumerateArray().ToList() : null;

    private static double? Number(JsonElement element, string name) =>
        Member(element, name) is { ValueKind: JsonValueKind.Number } n && n.TryGetDouble(out var value) ? value : null;

    private static int? Int(JsonElement element, string name) =>
        Member(element, name) is { ValueKind: JsonValueKind.Number } n && n.TryGetInt32(out var value) ? value : null;

    private static bool Bool(JsonElement element, string name) => Member(element, name)?.ValueKind == JsonValueKind.True;

    private static string? Text(JsonElement element, string name) =>
        Member(element, name) is { ValueKind: JsonValueKind.String } s ? s.GetString() : null;

    private static List<string>? Strings(JsonElement element, string name) =>
        Items(element, name) is { } items && items.All(i => i.ValueKind == JsonValueKind.String)
            ? items.Select(i => i.GetString()!).ToList()
            : null;
}

/// <summary>
/// The session on disk. The file is replaced in one step; writes may come from any thread and an older one never overwrites a newer.
/// </summary>
public sealed class SessionFile(string userData)
{
    private readonly object gate = new();
    private long written;

    public string Path { get; } = System.IO.Path.Combine(userData, "settings", "session.json");

    public SessionSnapshot? Read()
    {
        try { return File.Exists(Path) ? SessionSnapshot.FromJson(File.ReadAllText(Path)) : null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    /// <param name="generation">Counts up with every snapshot taken.</param>
    public void Write(SessionSnapshot snapshot, long generation)
    {
        var json = snapshot.ToJson();
        lock (gate)
        {
            if (generation <= written) return;
            try
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
                var temporary = Path + ".tmp";
                File.WriteAllText(temporary, json);
                File.Move(temporary, Path, overwrite: true);
                written = generation;
            }
            catch (IOException) { } // the previous session stays
            catch (UnauthorizedAccessException) { }
        }
    }
}

public sealed partial class PaneState
{
    public SessionPane SessionSnapshot()
    {
        var lower = Math.Max(0, HistoryIndex - Core.SessionSnapshot.HistoryReach);
        var upper = Math.Min(history.Count, HistoryIndex + Core.SessionSnapshot.HistoryReach + 1);
        var selection = Search != null ? FolderSelection() : Selection;
        var keep = selection.Count <= Core.SessionSnapshot.SelectionLimit;
        return new SessionPane(
            Path, history.GetRange(lower, upper - lower), HistoryIndex - lower, keep ? selection.ToList() : [], keep && (Search == null || (Anchor != null && selection.Contains(Anchor, PathUtil.Comparer))) ? Anchor : null,
            ViewMode, Sort, ShowHidden);
    }

    /// <summary>
    /// A pane as the session left it. A history that does not make sense (empty, an index off the end, a current entry that is not
    /// the path) is replaced by just the folder.
    /// </summary>
    public static PaneState Restore(SessionPane saved)
    {
        var pane = new PaneState(saved.Path, saved.ViewMode, saved.Sort, saved.ShowHidden);
        var restored = saved.History.Select(PathUtil.Normalize).ToList();
        if (saved.HistoryIndex >= 0 && saved.HistoryIndex < restored.Count && PathUtil.Comparer.Equals(restored[saved.HistoryIndex], pane.Path))
        {
            pane.history.Clear();
            pane.history.AddRange(restored);
            pane.memory.Clear();
            pane.memory.AddRange(restored.Select(_ => HistoryMemory.Empty)); // as long as the history, always
            pane.HistoryIndex = saved.HistoryIndex;
        }
        pane.Selection = saved.Selection.Select(PathUtil.Normalize).ToList();
        pane.Anchor = saved.Anchor == null ? null : PathUtil.Normalize(saved.Anchor);
        return pane;
    }
}

public sealed partial class BrowserState
{
    private BrowserState(TabState tab)
    {
        tabs = [tab];
        ActiveTabId = tab.Id;
    }

    /// <summary>What the session keeps of this tab (a window tab of the app is one state with one tab: its panes).</summary>
    public SessionTab SessionSnapshot()
    {
        var panes = ActiveTab.Panes;
        var active = 0;
        for (var i = 0; i < panes.Count; i++)
            if (panes[i].Id == ActiveTab.ActivePaneId) active = i;
        return new SessionTab(ActiveTab.Layout.Name(), active, panes.Select(p => p.SessionSnapshot()).ToList(), ActiveTab.Split.Col, ActiveTab.Split.Row);
    }

    /// <summary>Null for a tab without panes.</summary>
    public static BrowserState? Restore(SessionTab saved)
    {
        var panes = saved.Panes.Take(Core.SessionSnapshot.MaxPanesPerTab).Select(PaneState.Restore).ToList();
        if (panes.Count == 0) return null;
        var active = saved.ActivePane >= 0 && saved.ActivePane < panes.Count ? panes[saved.ActivePane] : panes[0];
        return new BrowserState(new TabState(panes, active.Id, layout: TabLayouts.Parse(saved.Layout), split: new SplitSizes(saved.SplitCol, saved.SplitRow)));
    }
}

/// <summary>Makes a saved pane safe to show when its folder is gone. Pure: the caller says what exists (off the UI thread).</summary>
public static class SessionSanitizer
{
    /// <summary><paramref name="path"/> when it is a folder, else its nearest ancestor that is; its root when nothing is.</summary>
    public static string NearestExistingFolder(string path, Func<string, bool> isFolder)
    {
        var candidate = PathUtil.Normalize(path);
        while (!PathUtil.IsRoot(candidate))
        {
            if (isFolder(candidate)) return candidate;
            var parent = PathUtil.Parent(candidate);
            if (parent == candidate) break;
            candidate = parent;
        }
        return candidate;
    }

    /// <summary>
    /// The folder a pane reopens at: its own, else the nearest parent that exists. When the drive or share itself is gone, or all
    /// that is left is where disks are mounted (<paramref name="mountRoots"/>), that says nothing about where the user was:
    /// <paramref name="home"/>.
    /// </summary>
    public static string ReopenFolder(string path, string home, IReadOnlyList<string> mountRoots, Func<string, bool> isFolder)
    {
        var wanted = PathUtil.Normalize(path);
        var nearest = NearestExistingFolder(wanted, isFolder);
        if (PathUtil.Same(nearest, wanted) && isFolder(nearest)) return nearest;
        var lost = !isFolder(nearest) || mountRoots.Any(r => PathUtil.Same(r, nearest));
        return lost && isFolder(home) ? PathUtil.Normalize(home) : nearest;
    }

    /// <summary>The pane with its folder resolved, vanished history entries dropped and the selection kept only in the same folder.</summary>
    public static SessionPane Sanitize(SessionPane pane, string home, IReadOnlyList<string> mountRoots, Func<string, bool> isFolder)
    {
        var known = new Dictionary<string, bool>(PathUtil.Comparer);
        bool Folder(string p) => known.TryGetValue(p, out var there) ? there : known[p] = isFolder(p);

        var current = PathUtil.Normalize(pane.Path);
        var resolved = ReopenFolder(current, home, mountRoots, Folder);
        var kept = new List<string>();
        var index = 0;
        for (var i = 0; i < pane.History.Count; i++)
        {
            var isCurrent = i == pane.HistoryIndex;
            var entry = PathUtil.Normalize(pane.History[i]);
            var shown = isCurrent ? resolved : Folder(entry) ? entry : null;
            if (shown == null) continue;
            if (kept.Count > 0 && PathUtil.Comparer.Equals(kept[^1], shown))
            {
                if (isCurrent) index = kept.Count - 1;
                continue;
            }
            kept.Add(shown);
            if (isCurrent) index = kept.Count - 1;
        }
        if (index >= kept.Count || !PathUtil.Comparer.Equals(kept.Count > 0 ? kept[index] : "", resolved))
        {
            kept = [resolved];
            index = 0;
        }
        var same = PathUtil.Comparer.Equals(resolved, current);
        return pane with
        {
            Path = resolved, History = kept, HistoryIndex = index,
            Selection = same ? pane.Selection : [], Anchor = same ? pane.Anchor : null,
        };
    }
}
