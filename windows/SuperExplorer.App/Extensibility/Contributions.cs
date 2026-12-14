using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>One row of the sidebar: a folder a click navigates to.</summary>
public sealed record SidebarItem(string Path, string Title);

/// <summary>A block of the sidebar. <see cref="Items"/> may ask the system (off the UI thread); the rows appear when it answers.</summary>
public sealed record SidebarSectionContribution(
    string Id, int Order, string? Title, Func<WindowContext, Task<IReadOnlyList<SidebarItem>>> Items) : IContribution;

/// <summary>What a pane shows: a XAML element that follows the model by itself.</summary>
public interface IPaneView
{
    FrameworkElement Element { get; }
    /// <summary>Gives the view the keyboard.</summary>
    void FocusContent();
}

/// <summary>A way to show a folder; <see cref="Id"/> is the pane's <c>ViewMode</c>.</summary>
public sealed record ViewContribution(string Id, int Order, string Label, Func<PaneContext, IPaneView> Create) : IContribution;

/// <summary>Takes the place of a pane's view while <see cref="Matches"/> (the unreadable folder; later search results). First match wins.</summary>
public sealed record PaneOverrideContribution(
    string Id, int Order, Func<PaneContext, bool> Matches, Func<PaneContext, IPaneView> Create) : IContribution;

/// <summary>A bar across the window, under the menu bar (navigation and the address bar).</summary>
public sealed record TopBarContribution(string Id, int Order, Func<WindowContext, FrameworkElement> Create) : IContribution;

public enum StatusRegion { Left, Right }

public sealed record StatusItemContribution(
    string Id, int Order, StatusRegion Region, Func<WindowContext, FrameworkElement> Create) : IContribution;
