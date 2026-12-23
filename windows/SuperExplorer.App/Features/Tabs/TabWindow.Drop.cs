using Microsoft.UI.Xaml;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.ApplicationModel.DataTransfer.DragDrop;

namespace SuperExplorer.App.Features.Tabs;

/// <summary>Files dropped on a tab go into the folder it shows, by Explorer's rules (<see cref="TabDrop"/>).</summary>
public sealed partial class TabWindow
{
    private void TakeFiles(BrowserTab tab)
    {
        tab.Item.AllowDrop = true;
        tab.Item.DragOver += async (_, args) =>
        {
            if (!args.DataView.Contains(StandardDataFormats.StorageItems)) return; // a tab being reordered is the strip's
            if (tab.Context.Model.ActivePane.IsSuperDrop) { args.Handled = true; args.AcceptedOperation = DataPackageOperation.None; return; } // the map takes no files by tab
            args.Handled = true;
            args.AcceptedOperation = DataPackageOperation.None;
            var deferral = args.GetDeferral();
            try
            {
                var folder = tab.Context.Model.ActivePane.Path;
                var (_, effect) = await ReadAsync(args, folder);
                args.AcceptedOperation = Answer(effect, args.AllowedOperations);
                if (args.AcceptedOperation != DataPackageOperation.None)
                    args.DragUIOverride.Caption = $"{(effect == TabDropEffect.Move ? "Move" : "Copy")} to {PathUtil.Name(folder)}";
            }
            finally { deferral.Complete(); }
        };
        tab.Item.Drop += async (_, args) =>
        {
            if (!args.DataView.Contains(StandardDataFormats.StorageItems)) return;
            args.Handled = true;
            if (tab.Context.Model.ActivePane.IsSuperDrop) return;
            var pane = tab.Context.Model.ActivePane.Id;
            var folder = tab.Context.Model.ActivePane.Path;
            IReadOnlyList<string> paths;
            TabDropEffect effect;
            var deferral = args.GetDeferral();
            try
            {
                (paths, effect) = await ReadAsync(args, folder);
                args.AcceptedOperation = Answer(effect, args.AllowedOperations);
            }
            finally { deferral.Complete(); } // the source waits for this, not for the copying
            if (args.AcceptedOperation == DataPackageOperation.None) return;
            await FileOpsFeature.For(tab.Context).TransferAsync(pane, paths, folder, effect == TabDropEffect.Move);
        };
    }

    private static async Task<(IReadOnlyList<string> Paths, TabDropEffect Effect)> ReadAsync(DragEventArgs args, string folder)
    {
        var modifiers = args.Modifiers;
        IReadOnlyList<string> paths;
        try
        {
            var items = await args.DataView.GetStorageItemsAsync();
            paths = items.Select(i => i.Path).Where(p => p.Length > 0).ToList();
            // something without a path (inside a phone, a zip) cannot be moved or copied by name
            if (paths.Count != items.Count) paths = [];
        }
        catch (System.Runtime.InteropServices.COMException) { paths = []; }
        return (paths, TabDrop.Decide(paths, folder,
            modifiers.HasFlag(DragDropModifiers.Control), modifiers.HasFlag(DragDropModifiers.Shift)));
    }

    /// <summary>
    /// What the source is told. Never "move", also for a move: the app moves the files itself, and a source told "move" may delete
    /// what it thinks were copied.
    /// </summary>
    private static DataPackageOperation Answer(TabDropEffect effect, DataPackageOperation allowed) =>
        effect == TabDropEffect.None ? DataPackageOperation.None
        : allowed.HasFlag(DataPackageOperation.Copy) ? DataPackageOperation.Copy
        : allowed.HasFlag(DataPackageOperation.Link) ? DataPackageOperation.Link
        : DataPackageOperation.None;
}
