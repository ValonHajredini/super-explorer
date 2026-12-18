using Microsoft.UI.Input;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;
using Windows.System;
using Windows.UI.Core;

namespace SuperExplorer.App.Features.Opening;

/// <summary>File ▸ Open (Enter, double-click): a folder is entered, a file opens in its default app. View ▸ Refresh (F5).</summary>
public sealed class OpeningFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Commands.Add(new Command("file.open", 10, "Open", OpenAsync)
        {
            Keys = KeyChord.Parse("enter"),
            KeysNeedFileFocus = true,
            Menu = new MenuPlacement("File"),
            When = context => context.Pane.Selection.Count > 0,
        });
        app.Commands.Add(new Command("view.refresh", 90, "Refresh", context => context.Window.Model.ReloadAsync(context.PaneId))
        {
            Keys = KeyChord.Parse("f5"),
            Menu = new MenuPlacement("View", 1),
        });
    }

    private static async Task OpenAsync(CommandContext context)
    {
        var selection = context.Selection;
        var from = context.Path;
        // shortcuts and links are read first: that asks the disk (perhaps a slow share), so not on the UI thread
        var links = selection.Any(e => e.IsLink)
            ? await Task.Run(() => LinkPlan.For(selection, ShellLinks.Resolve))
            : new LinkPlan(selection, []);
        var plan = OpenPlan.For(links.Entries);
        if (plan.Enter is { } folder)
        {
            // the user may have gone elsewhere while a slow link was read
            if (!PathUtil.Same(from, context.Path)) return;
            // Ctrl+double-click: a tab of its own, as in Explorer
            if (context.Window.Host is { } host && InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control)
                    .HasFlag(CoreVirtualKeyStates.Down))
                host.OpenTab(folder, context.Window);
            else await context.Window.Model.NavigateAsync(context.PaneId, folder);
            return;
        }
        // pictures and videos open in the viewer (← → step through the folder); anything else goes to its default app
        if (plan.Files.Count > 0 && links.Broken.Count == 0 && MediaViewer.MediaViewerFeature.TryOpen(context)) return;
        foreach (var file in plan.Files)
        {
            if (await context.Window.Services.OpenFileAsync(file) is { } why)
            {
                await context.Window.TellAsync($"“{PathUtil.Name(file)}” couldn’t be opened.", why);
                return;
            }
        }
        if (links.Broken.Count > 0)
            await context.Window.TellAsync(
                $"“{links.Broken[0]}” can’t be opened.", "The original item can’t be found. It may have been moved, renamed or deleted.");
    }
}
