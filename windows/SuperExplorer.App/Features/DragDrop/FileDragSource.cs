using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.Storage;

namespace SuperExplorer.App.Features.DragDrop;

/// <summary>
/// Drags files out of a list or a grid: the icon and the name ARE the file (a press anywhere else draws the selection rectangle),
/// four points of movement start the drag, a row inside the selection takes the whole selection along. What other programs get is
/// the files as storage items, which is what Explorer and every drop target read.
/// </summary>
internal static class FileDragSource
{
    private const double Threshold = 6;

    /// <summary>What the last drag out of this window carried (the driver's <c>state</c>).</summary>
    public static object? Last { get; private set; }

    public static void Attach(PaneContext context, ListViewBase list, Marquee? marquee, Func<object?, FileEntry?> entryOf)
    {
        Point? pressed = null;
        FileEntry? pressedEntry = null;
        IReadOnlyList<string> carried = [];
        var started = false;
        var window = context.Window;

        list.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, args) =>
        {
            pressed = null;
            pressedEntry = null;
            var point = args.GetCurrentPoint(list);
            if (args.Pointer.PointerDeviceType == PointerDeviceType.Touch || !point.Properties.IsLeftButtonPressed) return;
            var onFile = false;
            SelectorItem? container = null;
            for (var at = args.OriginalSource as DependencyObject; at != null && !ReferenceEquals(at, list); at = VisualTreeHelper.GetParent(at))
            {
                if (at is ScrollBar) return;
                if (at is FrameworkElement { Tag: "file" }) onFile = true;
                if (at is SelectorItem item) container = item;
            }
            if (!onFile || container == null || entryOf(list.ItemFromContainer(container)) is not { } entry) return;
            pressed = point.Position;
            pressedEntry = entry;
        }), handledEventsToo: true);

        list.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler(async (_, args) =>
        {
            if (pressed is not { } from || pressedEntry is not { } entry || started) return;
            var point = args.GetCurrentPoint(list);
            if (!point.Properties.IsLeftButtonPressed || marquee?.IsActive == true) { pressed = null; return; }
            if (Math.Abs(point.Position.X - from.X) < Threshold && Math.Abs(point.Position.Y - from.Y) < Threshold) return;
            pressed = null;
            var selection = context.Pane.Selection;
            carried = selection.Contains(entry.Path, PathUtil.Comparer) ? selection.ToList() : [entry.Path];
            started = true;
            try { await list.StartDragAsync(point); }
            catch (System.Runtime.InteropServices.COMException) { started = false; } // a drag is already going on
        }), handledEventsToo: true);

        list.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => pressed = null), handledEventsToo: true);

        list.DragStarting += async (_, args) =>
        {
            var paths = carried;
            if (paths.Count == 0) { args.Cancel = true; started = false; return; }
            var deferral = args.GetDeferral();
            try
            {
                args.Data.RequestedOperation = DataPackageOperation.Copy | DataPackageOperation.Move | DataPackageOperation.Link;
                var items = await StorageItemsAsync(paths);
                if (items.Count == 0) { args.Cancel = true; started = false; return; }
                args.Data.SetStorageItems(items, readOnly: false);
                args.Data.SetData(FileDrag.Format, Environment.ProcessId.ToString());
                FileDrag.Begin(paths);
                Last = new { count = paths.Count, paths = paths.ToList(), image = await DragImage.SetAsync(window, list, args, paths, items.Count) };
            }
            finally { deferral.Complete(); }
        };
        list.DropCompleted += (_, _) =>
        {
            started = false;
            FileDrag.End();
            DropService.For(window).DragEnded();
        };
    }

    private static async Task<List<IStorageItem>> StorageItemsAsync(IReadOnlyList<string> paths)
    {
        var items = new List<IStorageItem>();
        foreach (var path in paths)
        {
            try
            {
                items.Add(Directory.Exists(PathUtil.Extended(path))
                    ? await StorageFolder.GetFolderFromPathAsync(path)
                    : await StorageFile.GetFileFromPathAsync(path));
            }
            catch (Exception) { } // gone, or a path the storage API will not take: the rest still goes
        }
        return items;
    }
}
