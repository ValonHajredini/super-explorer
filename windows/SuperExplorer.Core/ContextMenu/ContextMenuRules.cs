namespace SuperExplorer.Core;

/// <summary>What the app does with a line of the Windows menu, told by its verb.</summary>
public enum VerbKind
{
    /// <summary>Windows runs it.</summary>
    Windows,
    /// <summary>Taken out of the menu: the app has a line of its own for it.</summary>
    Remove,
    /// <summary>The line stays where Windows put it, but the app does it (cut marks, the journal, the test's stand-ins).</summary>
    App,
}

/// <summary>Which lines a selection gets — pure, so the rules are tested without a window.</summary>
public static class ContextMenuRules
{
    /// <summary>More items than this and the Windows part is left out: asking the shell about each would take too long, and a
    /// line must never act on only some of what is selected.</summary>
    public const int ShellLimit = 5_000;

    private static readonly HashSet<string> Programs = new(StringComparer.OrdinalIgnoreCase)
    {
        "exe", "com", "bat", "cmd", "msi", "scr", "pif", "lnk",
    };

    /// <summary>"Open with": files only. Never a folder, a program (it is run, not opened with) or a link (its target would be).</summary>
    public static bool ShowsOpenWith(IReadOnlyList<FileEntry> selection) =>
        selection.Count > 0 && selection.All(e => !e.IsDirectory && !e.IsLink && !Programs.Contains(e.Extension));

    /// <summary>
    /// Whether Windows can be asked about these items at all. A name ending in a dot or a space is read by the shell as another
    /// name ("a." is "a"), so a Windows line would act on the wrong file: such a selection gets the app's lines only.
    /// </summary>
    public static bool ShellCanName(IReadOnlyList<string> paths) =>
        paths.Count <= ShellLimit && paths.All(p => p.Split('\\').All(part => part.Length == 0 || part[^1] is not ('.' or ' ')));

    public static VerbKind Classify(string verb, bool background, bool sidebar)
    {
        switch (verb.ToLowerInvariant())
        {
            case "open" or "explore" or "opennewwindow" or "opennewprocess" or "opennewtab" or "openas" or "copyaspath":
                return VerbKind.Remove;
            // a sidebar row is not in the pane's selection, so what would act on that is not offered there
            case "delete" or "rename" or "paste" or "pastelink" when sidebar:
                return VerbKind.Remove;
            // the folder's own menu: the app's Paste line stands there, enabled by the app's clipboard
            case "paste" or "pastelink" when background:
                return VerbKind.Remove;
            // the sidebar row has its own Eject, which lets go of the folders it shows first
            case "eject" when sidebar:
                return VerbKind.Remove;
            case "cut" or "copy" or "paste" or "delete" or "rename" or "properties":
                return VerbKind.App;
            default:
                return VerbKind.Windows;
        }
    }

    /// <summary>A line of the "New" menu: <c>NewFolder</c>, or the extension of the file it makes (".txt").</summary>
    public static bool MakesNewItem(string verb) =>
        verb.Equals("NewFolder", StringComparison.OrdinalIgnoreCase) || verb.StartsWith('.') || verb.Equals("NewLink", StringComparison.OrdinalIgnoreCase);

    /// <summary>What "Copy as path" puts on the clipboard, as Explorer writes it: each path in quotes, one per line.</summary>
    public static string CopyPathText(IEnumerable<string> paths) => string.Join("\r\n", paths.Select(p => $"\"{p}\""));
}
