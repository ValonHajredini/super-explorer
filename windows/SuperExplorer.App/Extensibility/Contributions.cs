using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>One row of the sidebar: a folder a click navigates to.</summary>
public sealed record SidebarItem(string Path, string Title)
{
    /// <summary>Greyed: the folder cannot be reached. Give such a row an <see cref="Activate"/>.</summary>
    public bool IsDimmed { get; init; }
    public string? ToolTip { get; init; }
    /// <summary>Run by a click instead of going to <see cref="Path"/>.</summary>
    public Func<Task>? Activate { get; init; }
    /// <summary>The row's right-click menu.</summary>
    public IReadOnlyList<SidebarAction> Menu { get; init; } = [];
    /// <summary>A small button at the end of the row (a drive's eject).</summary>
    public SidebarAction? Button { get; init; }
    /// <summary>A coloured dot instead of the folder's icon (0xRRGGBB; a tag's colour); <see cref="Hollow"/> draws a ring (a tag with no colour).</summary>
    public uint? TintRgb { get; init; }
    public bool Hollow { get; init; }
    /// <summary>The row is highlighted although it names no folder the pane is in (the tag whose list the pane shows).</summary>
    public bool IsCurrent { get; init; }
    /// <summary>A Segoe Fluent glyph drawn as the row's icon instead of the folder's (Super Drop's row).</summary>
    public string? Glyph { get; init; }
}

/// <summary>A line of a row's menu, or its button. <see cref="Id"/> is part of the automation id.</summary>
public sealed record SidebarAction(string Id, string Title, Func<Task> Run)
{
    /// <summary>What a button shows.</summary>
    public string? Glyph { get; init; }
}

/// <summary>Something at the very top of the sidebar, above its sections (the Drop Stack's card).</summary>
public sealed record SidebarHeaderContribution(string Id, int Order, Func<WindowContext, FrameworkElement> Create) : IContribution;

/// <summary>Something pinned under the sidebar's rows.</summary>
public sealed record SidebarFooterContribution(string Id, int Order, Func<WindowContext, FrameworkElement> Create) : IContribution;

/// <summary>A block of the sidebar. <see cref="Items"/> may ask the system (off the UI thread); the rows appear when it answers.</summary>
public sealed record SidebarSectionContribution(
    string Id, int Order, string? Title, Func<WindowContext, Task<IReadOnlyList<SidebarItem>>> Items) : IContribution
{
    /// <summary>Hands the section what to call when its rows changed; called once per window.</summary>
    public Action<WindowContext, Action>? Watch { get; init; }
    /// <summary>True while the user has switched the section off in Settings (the section is not shown, whatever it holds).</summary>
    public Func<Services.AppServices, bool>? IsOff { get; init; }
    /// <summary>The header stays when there are no rows (something can be dropped on it).</summary>
    public bool KeepWhenEmpty { get; init; }
    /// <summary>The rows can be dragged; the data carries the row's path under this format.</summary>
    public string? DragFormat { get; init; }
    /// <summary>What a drop on the section does: the data and the row it goes before (0 = the first).</summary>
    public Func<WindowContext, Windows.ApplicationModel.DataTransfer.DataPackageView, int, Task>? Drop { get; init; }
    /// <summary>Null = no drop is taken.</summary>
    public Func<Windows.ApplicationModel.DataTransfer.DataPackageView, bool>? CanDrop { get; init; }
}

/// <summary>What a pane shows: a XAML element that follows the model by itself.</summary>
public interface IPaneView
{
    FrameworkElement Element { get; }
    /// <summary>Gives the view the keyboard.</summary>
    void FocusContent();
}

/// <summary>A way to show a folder; <see cref="Id"/> is the pane's <c>ViewMode</c>.</summary>
public sealed record ViewContribution(string Id, int Order, string Label, Func<PaneContext, IPaneView> Create) : IContribution
{
    /// <summary>The view previews the selection itself (the column view): the preview pane stays away while it is the active pane's view.</summary>
    public bool HidesPreviewPane { get; init; }
}

/// <summary>Takes the place of a pane's view while <see cref="Matches"/> (the unreadable folder; later search results). First match wins.</summary>
public sealed record PaneOverrideContribution(
    string Id, int Order, Func<PaneContext, bool> Matches, Func<PaneContext, IPaneView> Create) : IContribution;

/// <summary>A bar across the window, under the menu bar (navigation and the address bar).</summary>
public sealed record TopBarContribution(string Id, int Order, Func<WindowContext, FrameworkElement> Create) : IContribution;

/// <summary>
/// Something that floats over the file area of the window (a notice); the element takes no clicks where it draws nothing. May be null
/// when the feature only needs to start something for the window.
/// </summary>
public sealed record OverlayContribution(string Id, int Order, Func<WindowContext, FrameworkElement?> Create) : IContribution;

/// <summary>A control at the right end of the toolbar (the view switch).</summary>
public sealed record ToolbarItemContribution(string Id, int Order, Func<WindowContext, FrameworkElement> Create) : IContribution;

public enum StatusRegion { Left, Right, Center }

public sealed record StatusItemContribution(
    string Id, int Order, StatusRegion Region, Func<WindowContext, FrameworkElement> Create) : IContribution;

/// <summary>
/// What a feature adds to the test driver's <c>state</c> answer, under <c>features.&lt;id&gt;</c>: anything JSON can hold. Asked on the UI
/// thread. Give every feature with visible state one, so its e2e asserts on state and not only on what is drawn.
/// </summary>
public sealed record TestStateContribution(string Id, int Order, Func<WindowContext, object?> Provide) : IContribution;

/// <summary>
/// A command only a test can reach, through the driver (the id is the request's <c>cmd</c>): a stand-in for what a test cannot do,
/// such as plugging in a drive. Runs on the UI thread with the request's JSON; what it returns is the answer.
/// </summary>
public sealed record TestCommandContribution(
    string Id, int Order, Func<WindowContext, System.Text.Json.JsonElement, Task<object?>> Run) : IContribution;

/// <summary>A page of the Settings window (its list on the left). Its content is the <see cref="SettingsSectionContribution"/>s that name it.</summary>
public sealed record SettingsPageContribution(string Id, int Order, string Title) : IContribution;

/// <summary>A block of controls on a Settings page: add controls to "general" (or any page) by contributing a section.</summary>
public sealed record SettingsSectionContribution(
    string Id, int Order, string PageId, Func<Features.Settings.SettingsContext, FrameworkElement> Create) : IContribution;
