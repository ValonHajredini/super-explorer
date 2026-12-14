using System.Text.Json;

namespace SuperExplorer.E2EKit;

/// <summary>What the app says about itself (the driver's <c>state</c>): windows → tabs → panes, what features report, the app.</summary>
public sealed record AppState(
    IReadOnlyList<WindowState> Windows, IReadOnlyDictionary<string, JsonElement> Features, InputState Input, AppInfoState App)
{
    public WindowState Window => Windows[0];
    /// <summary>The active pane of the first window's active tab.</summary>
    public PaneSnapshot Pane => Window.Tabs[Window.ActiveTab].Panes[Window.Tabs[Window.ActiveTab].ActivePane];

    /// <summary>What the feature with this id reports.</summary>
    public JsonElement Feature(string id) =>
        Features.TryGetValue(id, out var state) ? state : throw new E2EException($"No test state \"{id}\".");
}

/// <summary><see cref="Focused"/> is the automation id of what has the keyboard.</summary>
public sealed record WindowState(
    string Title, string Theme, string? Focused, int ActiveTab, IReadOnlyList<TabState> Tabs,
    FrameState? Frame = null, bool IsMaximized = false, long Handle = 0);

/// <summary>A window's place on the screen in pixels, while not maximised.</summary>
public sealed record FrameState(double X, double Y, double Width, double Height);

public sealed record TabState(int ActivePane, IReadOnlyList<PaneSnapshot> Panes);

public sealed record PaneSnapshot(
    string Path, IReadOnlyList<string> History, int HistoryIndex, IReadOnlyList<string>? Selection, int SelectionCount,
    string ViewMode, string SortKey, bool SortAscending, bool ShowHidden, string LoadState, string? Message,
    IReadOnlyList<string>? VisibleNames, int VisibleCount)
{
    /// <summary>The names of the selected entries.</summary>
    public List<string> SelectedNames => (Selection ?? []).Select(p => System.IO.Path.GetFileName(p)).ToList();
}

/// <summary>What reached the window's content: the proof that real input arrived.</summary>
public sealed record InputState(string Typed, PointerState? Pressed, PointerState? Released, int DragMoves);

/// <summary>A pointer position in the window content's own units (not pixels).</summary>
public sealed record PointerState(double X, double Y, bool Right);

public sealed record AppInfoState(
    int Pid, IReadOnlyList<string> FeatureClasses, IReadOnlyList<string> Commands, IReadOnlyList<string> Opened,
    string UserData, string Home, string? RecycleBin, string? ClipboardFile, ClipboardState? Clipboard, int Watched = 0);

public sealed record ClipboardState(IReadOnlyList<string> Paths, bool Cut);

/// <summary>The driver's answer to <c>menu</c>.</summary>
public sealed record MenuResult(bool Found, bool Enabled, bool Checked, bool Performed, string? Title, string? Key);
