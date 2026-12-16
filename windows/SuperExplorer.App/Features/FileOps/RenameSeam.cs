using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;

namespace SuperExplorer.App.Features.FileOps;

/// <summary>A view whose names can be edited where they are. It draws nothing for it: <see cref="InlineRename"/> does.</summary>
public interface IRenameableView : IPaneView
{
    /// <summary>A layer over the items, the size of the items' area, where the text box is put.</summary>
    Canvas RenameLayer { get; }
    /// <summary>
    /// Where the item's name is, in <see cref="RenameLayer"/>'s coordinates, scrolling it into view first; null when the view does
    /// not show it (yet).
    /// </summary>
    Rect? LocateName(string path);
    /// <summary>Where the name is now, without scrolling; null once it has left the screen.</summary>
    Rect? NameRect(string path);
    /// <summary>The item <paramref name="step"/> places after this one in the order shown, or null.</summary>
    FileEntry? Neighbour(string path, int step);
    /// <summary>Gives the keyboard to the item.</summary>
    void FocusItem(string path);
    /// <summary>Names are centred under their items (icons): the box is centred on the name too.</summary>
    bool NamesAreCentred => false;
    /// <summary>The view scrolled.</summary>
    event Action? Scrolled;
}

/// <summary>Which view shows which pane, so a command can edit a name in it. A view registers while it is on screen.</summary>
public static class RenameViews
{
    private static readonly ConditionalWeakTable<WindowContext, Dictionary<PaneId, IRenameableView>> Windows = [];

    public static void Register(PaneContext pane, IRenameableView view) => Windows.GetOrCreateValue(pane.Window)[pane.PaneId] = view;

    public static void Unregister(PaneContext pane, IRenameableView view)
    {
        if (Windows.TryGetValue(pane.Window, out var views) && views.TryGetValue(pane.PaneId, out var found) && found == view)
            views.Remove(pane.PaneId);
    }

    public static IRenameableView? Of(WindowContext window, PaneId pane) =>
        Windows.TryGetValue(window, out var views) ? views.GetValueOrDefault(pane) : null;
}
