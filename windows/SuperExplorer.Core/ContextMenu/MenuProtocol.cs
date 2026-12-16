namespace SuperExplorer.Core;

// What the app and its menu helper process say to each other, one JSON object per line.

/// <summary>A line of the app's own part of the menu. A null <see cref="Id"/> is a separator.</summary>
public sealed record MenuLine(string? Id, string Title = "", bool Enabled = true, bool Checked = false, bool IsDefault = false)
{
    /// <summary>A submenu.</summary>
    public IReadOnlyList<MenuLine>? Children { get; init; }
    /// <summary>The line the helper fills with the apps that open the selection.</summary>
    public const string OpenWith = "openwith";
    public static readonly MenuLine Separator = new((string?)null);
}

public sealed record MenuRequest
{
    /// <summary>The menu of the folder itself (empty space), not of items.</summary>
    public bool Background { get; init; }
    /// <summary>The folder shown; "" when the items have no common one (a sidebar row).</summary>
    public string Folder { get; init; } = "";
    public IReadOnlyList<string> Paths { get; init; } = [];
    /// <summary>A sidebar row's menu.</summary>
    public bool Sidebar { get; init; }
    /// <summary>With the Windows part (and so other programs' shell extensions).</summary>
    public bool Shell { get; init; } = true;
    public IReadOnlyList<MenuLine> Lines { get; init; } = [];
    /// <summary>Show it now; false only builds it (tests: a popup is modal).</summary>
    public bool Show { get; init; } = true;
    /// <summary>Screen pixels.</summary>
    public int X { get; init; }
    public int Y { get; init; }
    public bool Dark { get; init; }
    /// <summary>Shift was held: Windows' extra lines too.</summary>
    public bool Extended { get; init; }
    /// <summary>Tests: the helper hangs or dies instead of asking Windows ("hang", "crash"). Heard only with its test seams.</summary>
    public string? Fault { get; init; }
    /// <summary>The app's window, given the keyboard back when the menu closes.</summary>
    public long AppWindow { get; init; }
}

/// <summary>A line of the built menu, as a test reads it.</summary>
public sealed record MenuItemView(string Id, string Title, string Verb = "")
{
    public bool Enabled { get; init; } = true;
    public bool Checked { get; init; }
    public bool IsDefault { get; init; }
    public bool Separator { get; init; }
    public bool Submenu { get; init; }
    public IReadOnlyList<MenuItemView>? Children { get; init; }
}

/// <summary>A line to choose without the mouse: by the app's id, or by a Windows line's verb.</summary>
public sealed record MenuChoice(string? Id = null, string? Verb = null)
{
    /// <summary>Also let Windows run it. A test says so only for the lines of the "New" menu; nobody else's line ever runs there.</summary>
    public bool Run { get; init; }
}

/// <summary>App → helper. Type: menu, choose, cancel, properties, windows (list its own), closewindows.</summary>
public sealed record HostRequest(string Type, int Seq)
{
    public MenuRequest? Menu { get; init; }
    public MenuChoice? Choice { get; init; }
    public IReadOnlyList<string>? Paths { get; init; }
}

/// <summary>Helper → app. Type: built (the menu), chosen (kind: app, verb, windows, openwith, none), done.</summary>
public sealed record HostReply(string Type, int Seq)
{
    public IReadOnlyList<string>? Titles { get; init; }
    public IReadOnlyList<MenuItemView>? Items { get; init; }
    public IReadOnlyList<OpenWithApp>? Apps { get; init; }
    public bool ShellLoaded { get; init; }
    public string? Kind { get; init; }
    public string? Id { get; init; }
    public string? Verb { get; init; }
    public bool Shift { get; init; }
    public string? Error { get; init; }
}
