using System.Runtime.InteropServices;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;

namespace SuperExplorer.App.Features.Share;

/// <summary>
/// File ▸ Share: the selected files go to the Windows share window (the one every app opens), which offers the apps, people and
/// devices Windows knows. Folders can't be shared, so the line is there for files only. Under e2e nothing is shown and nothing is
/// ever sent: the offer is recorded (<c>features.share</c>).
/// </summary>
public sealed class ShareFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        static bool Shareable(CommandContext c) =>
            c.Window.Model.Entries(c.PaneId).State == LoadState.Loaded && c.Selection.Count > 0 && c.Selection.All(e => !e.IsDirectory);

        app.Commands.Add(new Command("file.share", 38, "Share", c => ShareService.ShareAsync(c.Window, c.Selection.Select(e => e.Path).ToList()))
        {
            Menu = new MenuPlacement("File", 4),
            When = Shareable,
        });
        // the Windows menu has its own Share line; ours is for when it is not there
        app.ContextMenuItems.Add(new ContextMenuContribution("share", 25, ContextMenuGroup.Extras, MenuTarget.Items)
            { Command = "file.share", OnlyWithoutShell = true });

        app.TestStates.Add(new TestStateContribution("share", 71, _ => new { offers = ShareService.Offers.ToList(), shown = ShareService.Shown }));
    }
}

internal static class ShareService
{
    public static readonly List<List<string>> Offers = [];
    public static int Shown;

    [ComImport, Guid("3A3DCD6C-3EAB-43DC-BCDE-45671CE800C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDataTransferManagerInterop
    {
        IntPtr GetForWindow(IntPtr appWindow, in Guid riid);
        void ShowShareUIForWindow(IntPtr appWindow);
    }

    private static readonly Guid DataTransferManagerId = new("a5caee9b-8708-49d1-8d36-67d25a8da00c");

    public static async Task ShareAsync(WindowContext window, IReadOnlyList<string> paths)
    {
        if (paths.Count == 0) return;
        Offers.Add(paths.ToList());
        window.Services.Log.Write($"share {string.Join(" | ", paths)}");
        if (window.Services.Environment.IsE2E) return; // nothing may ever be sent by a test
        var handle = window.Host?.Handle ?? 0;
        if (handle == 0) return;
        try
        {
            var files = new List<IStorageItem>();
            foreach (var path in paths) files.Add(await StorageFile.GetFileFromPathAsync(path));
            var interop = DataTransferManager.As<IDataTransferManagerInterop>();
            var manager = WinRT.MarshalInterface<DataTransferManager>.FromAbi(interop.GetForWindow(handle, DataTransferManagerId));
            void Requested(DataTransferManager sender, DataRequestedEventArgs args)
            {
                manager.DataRequested -= Requested;
                args.Request.Data.Properties.Title = files.Count == 1 ? files[0].Name : $"{files.Count} files";
                args.Request.Data.SetStorageItems(files);
            }
            manager.DataRequested += Requested;
            interop.ShowShareUIForWindow(handle);
            Shown++;
        }
        catch (Exception e) when (e is COMException or FileNotFoundException or UnauthorizedAccessException or InvalidCastException)
        {
            await window.TellAsync("The share window couldn’t be opened.", e is FileNotFoundException ? "A file is no longer there." : e.Message);
        }
    }
}
