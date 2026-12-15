namespace SuperExplorer.Core;

// The launcher's rules (the port of LB1): which set applies to a folder, which items fit a folder, what the default set is, what
// the bar says about where its set comes from. Pure and unit-tested; the app only draws the answers.

/// <summary>A ready-made "Show when" condition the setup sheet offers, besides "Always" and "Custom pattern…".</summary>
public sealed record LauncherWhenPreset(string Id, IReadOnlyList<string> Patterns, string Title)
{
    /// <summary>Visual Studio opens a folder that holds a solution or a project.</summary>
    public static readonly LauncherWhenPreset VisualStudioProject = new(
        "vs", ["*.sln", "*.slnx", "*.csproj", "*.vbproj", "*.fsproj", "*.vcxproj"], "Has a Visual Studio solution or project");
    public static readonly LauncherWhenPreset PackageJson = new("package-json", ["package.json"], "Has package.json");
    public static readonly LauncherWhenPreset Gradle = new("gradle", ["build.gradle*"], "Has build.gradle");

    public static readonly IReadOnlyList<LauncherWhenPreset> All = [VisualStudioProject, PackageJson, Gradle];
}

/// <summary>How a known app is started on a folder.</summary>
public enum LauncherStyle
{
    /// <summary>The folder is the program's working directory and nothing else (a terminal: Windows Terminal reads <c>;</c> in its arguments as a separator).</summary>
    WorkingDirectory,
    /// <summary>The folder is the one argument (an editor, a Git client) and the working directory too.</summary>
    FolderArgument,
}

/// <summary>How an app is looked for besides its App Paths entry and known places.</summary>
public enum LauncherFinder { None, VsWhere }

/// <summary>An app the launcher knows how to find (by program name and known places — never a hard-coded user path) and where it is worth offering.</summary>
public sealed record LauncherAppCandidate(string Id, string Name)
{
    /// <summary>Program names registered under App Paths (<c>Code.exe</c>).</summary>
    public IReadOnlyList<string> ExeNames { get; init; } = [];
    /// <summary>Places to look, with environment variables (<c>%LOCALAPPDATA%\Programs\Microsoft VS Code\Code.exe</c>).</summary>
    public IReadOnlyList<string> KnownPaths { get; init; } = [];
    public LauncherFinder Finder { get; init; }
    public LauncherShowWhen Fit { get; init; } = LauncherShowWhen.Always;
    /// <summary>Part of the default set, in this position (null = known, but only offered when picked).</summary>
    public int? DefaultRank { get; init; }
    public LauncherStyle Style { get; init; } = LauncherStyle.FolderArgument;
    /// <summary>Only in the default set when the app with this id is not installed (PowerShell stands in for Windows Terminal).</summary>
    public string? OnlyWithout { get; init; }
}

public static class LauncherDefaults
{
    private const string Local = "%LOCALAPPDATA%";
    private const string Programs = "%ProgramFiles%";

    /// <summary>
    /// Known apps. The default set is the ranked ones that are installed: Windows Terminal (PowerShell when there is none), then
    /// whichever of Visual Studio Code, Visual Studio, GitHub Desktop, Fork and Git Bash exist; nothing else is offered unless the user adds it.
    /// </summary>
    public static readonly IReadOnlyList<LauncherAppCandidate> Candidates =
    [
        new("terminal", "Windows Terminal")
        {
            ExeNames = ["wt.exe"], KnownPaths = [Local + @"\Microsoft\WindowsApps\wt.exe"], DefaultRank = 1, Style = LauncherStyle.WorkingDirectory,
        },
        new("powershell", "PowerShell")
        {
            ExeNames = ["pwsh.exe"],
            KnownPaths = [Programs + @"\PowerShell\7\pwsh.exe", @"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"],
            DefaultRank = 1, Style = LauncherStyle.WorkingDirectory, OnlyWithout = "terminal",
        },
        new("vscode", "Visual Studio Code")
        {
            ExeNames = ["Code.exe"], KnownPaths = [Local + @"\Programs\Microsoft VS Code\Code.exe", Programs + @"\Microsoft VS Code\Code.exe"], DefaultRank = 2,
        },
        new("vs", "Visual Studio")
        {
            ExeNames = ["devenv.exe"], Finder = LauncherFinder.VsWhere, Fit = LauncherShowWhen.Has(LauncherWhenPreset.VisualStudioProject.Patterns), DefaultRank = 3,
        },
        new("github-desktop", "GitHub Desktop")
        {
            ExeNames = ["GitHubDesktop.exe"], KnownPaths = [Local + @"\GitHubDesktop\GitHubDesktop.exe"], DefaultRank = 4,
        },
        new("fork", "Fork") { ExeNames = ["Fork.exe"], KnownPaths = [Local + @"\Fork\Fork.exe"], DefaultRank = 5 },
        new("git-bash", "Git Bash")
        {
            KnownPaths = [Programs + @"\Git\git-bash.exe", Local + @"\Programs\Git\git-bash.exe"], DefaultRank = 6, Style = LauncherStyle.WorkingDirectory,
        },
        new("cursor", "Cursor") { KnownPaths = [Local + @"\Programs\cursor\Cursor.exe"] },
        new("notepad++", "Notepad++") { ExeNames = ["notepad++.exe"], KnownPaths = [Programs + @"\Notepad++\notepad++.exe"] },
        new("sublime", "Sublime Text") { ExeNames = ["sublime_text.exe"], KnownPaths = [Programs + @"\Sublime Text\sublime_text.exe"] },
        new("rider", "JetBrains Rider")
        {
            ExeNames = ["rider64.exe"], Fit = LauncherShowWhen.Has(LauncherWhenPreset.VisualStudioProject.Patterns),
        },
    ];

    /// <summary>The candidate with this id.</summary>
    public static LauncherAppCandidate? Candidate(string? id) => id == null ? null : Candidates.FirstOrDefault(c => c.Id == id);

    /// <summary>The candidate a program is, by file name (a picked <c>Code.exe</c> is Visual Studio Code).</summary>
    public static LauncherAppCandidate? CandidateForProgram(string path)
    {
        var file = System.IO.Path.GetFileName(path);
        return Candidates.FirstOrDefault(c => c.ExeNames.Contains(file, StringComparer.OrdinalIgnoreCase));
    }

    /// <summary>Where a newly added app fits (Visual Studio where there is a solution; anything else anywhere). The user changes it in the sheet.</summary>
    public static LauncherShowWhen SuggestedFit(string path) => CandidateForProgram(path)?.Fit ?? LauncherShowWhen.Always;

    /// <summary>
    /// The default set: the ranked candidates for which <paramref name="installedPath"/> finds a program, in rank order. (The app asks the
    /// system — App Paths and known places — so nothing here knows a path.)
    /// </summary>
    public static IReadOnlyList<LauncherItem> Items(Func<LauncherAppCandidate, string?> installedPath)
    {
        var found = new Dictionary<string, string>(StringComparer.Ordinal);
        string? Find(LauncherAppCandidate c)
        {
            if (found.TryGetValue(c.Id, out var path)) return path;
            if (installedPath(c) is { } p) found[c.Id] = p;
            return found.GetValueOrDefault(c.Id);
        }
        var items = new List<LauncherItem>();
        foreach (var c in Candidates.Where(c => c.DefaultRank != null).OrderBy(c => c.DefaultRank))
        {
            if (c.OnlyWithout is { } other && Candidate(other) is { } stand && Find(stand) != null) continue;
            if (Find(c) is not { } program) continue;
            // a stable id, so the bar's buttons survive a re-resolve
            items.Add(new LauncherItem("default:" + c.Id, new LauncherAppKind(program, c.Id), c.Fit));
        }
        return items;
    }
}

/// <summary>The set the bar shows for a folder.</summary>
public sealed record LauncherResolved(string Folder, IReadOnlyList<LauncherItem> Items, bool Inherit, bool IsDefault);

public static class LauncherRules
{
    /// <summary>Only the first nine items have Alt+1 … Alt+9.</summary>
    public const int ShortcutCount = 9;

    private static LauncherSet? Get(IReadOnlyDictionary<string, LauncherSet> sets, string key) =>
        sets.TryGetValue(key, out var set) ? set : sets.FirstOrDefault(s => PathUtil.Comparer.Equals(s.Key, key)).Value;

    /// <summary>
    /// The set that applies to <paramref name="path"/>: the folder's own set (whatever its <c>Inherit</c> flag), else the nearest ancestor whose
    /// set is shared with subfolders — a set with <c>Inherit == false</c> serves its own folder only. Null when nothing applies.
    /// </summary>
    public static (string Folder, LauncherSet Set)? ResolveSet(string path, IReadOnlyDictionary<string, LauncherSet> sets)
    {
        var start = LauncherKey.Normalize(path);
        if (Get(sets, start) is { } own) return (start, own);
        var current = start;
        while (!PathUtil.IsRoot(current))
        {
            var parent = PathUtil.Parent(current);
            if (parent == current) break;
            current = parent;
            if (Get(sets, current) is { Inherit: true } set) return (current, set);
        }
        return null;
    }

    /// <summary>
    /// What the bar shows for <paramref name="path"/>: the nearest saved set wins; with none, the default set, which lives on the home folder
    /// (and, being the app-wide default, also serves folders outside home that no saved set covers).
    /// </summary>
    public static LauncherResolved Resolve(
        string path, IReadOnlyDictionary<string, LauncherSet> saved, IReadOnlyList<LauncherItem> defaultItems, string home)
    {
        var homeKey = LauncherKey.Normalize(home);
        var sets = new Dictionary<string, LauncherSet>(saved, PathUtil.Comparer);
        var homeIsSaved = Get(saved, homeKey) != null;
        if (!homeIsSaved) sets[homeKey] = new LauncherSet(defaultItems, true);
        var resolved = ResolveSet(path, sets);
        // nothing covers the path (outside home, or below a "this folder only" home set): the home set when it is shared with
        // subfolders, else the built-in default — never a "this folder only" set
        var homeSet = Get(sets, homeKey) ?? new LauncherSet(defaultItems, true);
        if (resolved is { } r)
        {
            var fromDefault = !homeIsSaved && PathUtil.Comparer.Equals(r.Folder, homeKey);
            return new LauncherResolved(r.Folder, r.Set.Items, r.Set.Inherit, fromDefault);
        }
        return new LauncherResolved(homeKey, homeSet.Inherit ? homeSet.Items : defaultItems, true, !homeIsSaved || !homeSet.Inherit);
    }

    /// <summary>What <paramref name="folder"/> would use if it had no set of its own (the sheet's "Same as …").</summary>
    public static LauncherResolved Inherited(
        string folder, IReadOnlyDictionary<string, LauncherSet> saved, IReadOnlyList<LauncherItem> defaultItems, string home)
    {
        var rest = new Dictionary<string, LauncherSet>(saved, PathUtil.Comparer);
        rest.Remove(LauncherKey.Normalize(folder));
        return Resolve(folder, rest, defaultItems, home);
    }

    /// <summary>The items that fit a folder holding <paramref name="names"/> (an item with no condition always does), in order.</summary>
    public static IReadOnlyList<LauncherItem> Visible(IEnumerable<LauncherItem> items, IEnumerable<string> names)
    {
        var list = items.ToList();
        return Visible(list, LauncherGlob.Matched(Patterns(list), names));
    }

    /// <summary>The same, from what a folder's names already matched: the folder is read and matched once, off the UI thread.</summary>
    public static IReadOnlyList<LauncherItem> Visible(IEnumerable<LauncherItem> items, IReadOnlySet<string> matched) =>
        items.Where(i => i.ShowWhen.Holds(matched)).ToList();

    /// <summary>Every distinct pattern the items' conditions ask about (none when no item is conditional).</summary>
    public static IReadOnlySet<string> Patterns(IEnumerable<LauncherItem> items) =>
        items.Where(i => i.ShowWhen.Patterns != null).SelectMany(i => i.ShowWhen.Patterns!).ToHashSet(StringComparer.Ordinal);

    /// <summary>Does any item need the folder's names (the folder is read only then)?</summary>
    public static bool NeedsNames(IEnumerable<LauncherItem> items) => items.Any(i => i.ShowWhen.Patterns != null);

    /// <summary>The folder an "Open here" acts on: the one selected folder, else the pane's own folder.</summary>
    public static string LaunchTarget(string folder, IReadOnlyList<FileEntry> selection) =>
        selection is [{ IsDirectory: true } one] ? one.Path : folder;
}

/// <summary>What the bar says about where its set comes from.</summary>
public sealed record LauncherOrigin(string Text, string Name)
{
    /// <summary>
    /// Own set shared with subfolders: "Set on Projects · used by all subfolders"; own set for this folder only: "Set on this folder";
    /// the set of an ancestor: "Set on Projects · used by api-server › src › auth".
    /// </summary>
    public static LauncherOrigin Label(string path, LauncherResolved resolved)
    {
        var here = LauncherKey.Normalize(path);
        var from = LauncherKey.Normalize(resolved.Folder);
        var name = PathUtil.Name(from);
        if (PathUtil.Comparer.Equals(here, from))
        {
            if (resolved.Inherit) return new($"Set on {name} · used by all subfolders", name);
            return new("Set on this folder", "this folder");
        }
        if (PathUtil.IsInside(here, from))
        {
            var chain = string.Join(" › ", here[from.Length..].Split('\\', StringSplitOptions.RemoveEmptyEntries));
            return new($"Set on {name} · used by {chain}", name);
        }
        // not below the set's folder (another drive): the home set or the default that lives on home serves it
        return new($"Set on {name} · used by all subfolders", name);
    }
}
