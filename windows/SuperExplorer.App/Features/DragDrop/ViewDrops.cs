using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DragDrop;

/// <summary>
/// What a file view (the details list, the icon grid) does about drag and drop: its files can be dragged out, and it takes drops —
/// on a folder row or tile into that folder, anywhere else into the folder the pane shows. One call from the view.
/// </summary>
internal static class ViewDrops
{
    public static void Attach(PaneContext context, ListViewBase list, Marquee? marquee, Func<object?, FileEntry?> entryOf)
    {
        FileDragSource.Attach(context, list, marquee, entryOf);
        DropTargets.Attach(context.Window, list, args => SiteAt(context, list, entryOf, DropTargets.Under(args, list)));
    }

    /// <summary>
    /// A folder under the pointer DECIDES: it takes the drop or the drag is refused there (never falls through to the pane's
    /// folder). Anywhere else — a file, empty space — the pane's folder is the target.
    /// </summary>
    internal static DropSite SiteAt(PaneContext context, ListViewBase list, Func<object?, FileEntry?> entryOf, IEnumerable<DependencyObject> under)
    {
        foreach (var at in under)
        {
            if (at is not SelectorItem container) continue;
            if (entryOf(list.ItemFromContainer(container)) is { IsDirectory: true } entry)
                return Folder(context, entry.Path, container);
            break;
        }
        return new DropSite(context.PaneId, context.Pane.Path, "background");
    }

    public static DropSite Folder(PaneContext context, string path, FrameworkElement? light) =>
        new(context.PaneId, path, "entry:" + path, light, () => _ = context.Window.Model.NavigateAsync(context.PaneId, path));
}
