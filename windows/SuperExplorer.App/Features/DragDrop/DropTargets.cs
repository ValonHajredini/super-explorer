using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;

namespace SuperExplorer.App.Features.DragDrop;

/// <summary>
/// Where a drop would go: the folder, the pane the result is shown in, the element lit while it is over, and what happens when the
/// drag rests (<see cref="Open"/>: the folder opens, null for the pane's own background).
/// </summary>
internal sealed record DropSite(PaneId Pane, string Folder, string Kind, FrameworkElement? Light = null, Action? Open = null);

internal static class DropTargets
{
    /// <summary>
    /// Makes <paramref name="element"/> take files. <paramref name="site"/> says where a drag at that point would drop (null: the
    /// point takes nothing, and the drag over it is told no). A drag that is not of files is left to the element's other handlers.
    /// </summary>
    public static void Attach(WindowContext window, UIElement element, Func<DragEventArgs, DropSite?> site)
    {
        element.AllowDrop = true;
        element.DragEnter += async (_, args) => await OverAsync(window, args, site, dropping: false);
        element.DragOver += async (_, args) => await OverAsync(window, args, site, dropping: false);
        element.DragLeave += (_, _) => DropService.For(window).DragEnded();
        element.Drop += async (_, args) => await OverAsync(window, args, site, dropping: true);
    }

    /// <summary>
    /// The elements of <paramref name="subtree"/> under the pointer, the topmost first. A drag's <c>OriginalSource</c> is the element
    /// that took the drop (the list), not the row under the pointer, so rows and crumbs are found by where the pointer is.
    /// </summary>
    public static IEnumerable<DependencyObject> Under(DragEventArgs args, UIElement subtree) =>
        Microsoft.UI.Xaml.Media.VisualTreeHelper.FindElementsInHostCoordinates(args.GetPosition(null), subtree);

    public static bool CarriesFiles(DataPackageView data) =>
        FileDrag.IsOwn(data) || data.Contains(StandardDataFormats.StorageItems);

    /// <summary>The same decision for a real drag, and for the test seam: <paramref name="paths"/> dropped on <paramref name="site"/>.</summary>
    public static async Task<(DropDecision Decision, DropChoice? Choice)> DecideAsync(
        WindowContext window, DropSite site, IReadOnlyList<string> paths, DropEffects offered, DropKeys keys)
    {
        var decision = await DropService.For(window).DecideAsync(paths, site.Folder, offered, keys);
        return (decision, (decision as DropDecision.Accepted)?.Choice);
    }

    internal static async Task OverAsync(WindowContext window, DragEventArgs args, Func<DragEventArgs, DropSite?> resolve, bool dropping)
    {
        if (!CarriesFiles(args.DataView)) return; // a tab or a sidebar row being moved is somebody else's
        args.Handled = true;
        var service = DropService.For(window);
        args.AcceptedOperation = DataPackageOperation.None;
        var site = resolve(args);
        if (site == null)
        {
            service.Light(null);
            service.Hover(null, null);
            return;
        }
        var deferral = args.GetDeferral();
        DropDecision decision;
        IReadOnlyList<string> paths;
        var keys = FileDrag.KeysOf(args.Modifiers);
        var own = FileDrag.IsOwn(args.DataView);
        try
        {
            paths = await FileDrag.ReadAsync(args.DataView);
            decision = await service.DecideAsync(paths, site.Folder, FileDrag.Effects(args.AllowedOperations), keys);
            if (decision is DropDecision.Accepted accepted)
            {
                args.AcceptedOperation = FileDrag.Answer(accepted.Choice, args.AllowedOperations, own);
                if (args.AcceptedOperation != DataPackageOperation.None)
                {
                    args.DragUIOverride.IsCaptionVisible = true;
                    args.DragUIOverride.Caption = FileDrag.Caption(accepted.Choice, PathUtil.Name(site.Folder));
                }
            }
            if (!dropping)
            {
                var takes = args.AcceptedOperation != DataPackageOperation.None;
                service.Light(takes ? site.Light : null);
                service.Hover(takes && site.Open != null ? site.Folder : null, site.Open);
            }
        }
        finally { deferral.Complete() ; } // the source waits for this, not for the copying
        if (!dropping) return;
        service.DragEnded();
        if (decision is DropDecision.Accepted performed && args.AcceptedOperation != DataPackageOperation.None)
            await service.PerformAsync(site.Pane, site.Folder, performed, site.Kind, keys);
        else if (decision is DropDecision.Refused refused) service.Refused(site.Kind, site.Folder, refused, keys, paths);
    }
}
