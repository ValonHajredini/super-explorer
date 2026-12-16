using SuperExplorer.App.Model;

namespace SuperExplorer.App.Features.StatusBar;

/// <summary>What other features add to the status bar's words.</summary>
public static class StatusBarSeams
{
    /// <summary>How many groups the active pane's folder shows ("7 items, 3 groups"); null = none. Read on every update, so keep it cheap.</summary>
    public static Func<WindowContext, int>? GroupCount { get; set; }

    /// <summary>
    /// The measured size of a folder (folder sizes, w_27), null while it has none: a selected folder with a size is in the selection's
    /// total, one without keeps the "(—)". A lookup in memory; may be asked off the UI thread.
    /// </summary>
    public static Func<string, long?>? FolderSizes { get; set; }

    /// <summary>The folder sizes have new numbers: the bar adds the selection up again.</summary>
    public static event Action? FolderSizesChanged;
    public static void RaiseFolderSizesChanged() => FolderSizesChanged?.Invoke();
}
