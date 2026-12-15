using SuperExplorer.App.Model;

namespace SuperExplorer.App.Features.StatusBar;

/// <summary>What other features add to the status bar's words.</summary>
public static class StatusBarSeams
{
    /// <summary>How many groups the active pane's folder shows ("7 items, 3 groups"); null = none. Read on every update, so keep it cheap.</summary>
    public static Func<WindowContext, int>? GroupCount { get; set; }
}
