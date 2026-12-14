using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;

namespace SuperExplorer.App.Features.Favorites;

/// <summary>The sidebar's pinned folders: add (drag, command, right-click), reorder by drag, remove.</summary>
public sealed class FavoritesFeature : Feature
{
    private const string RowFormat = "SuperExplorer.Favorite";

    public override void Register(AppRegistry app)
    {
        app.SidebarSections.Add(new SidebarSectionContribution("favorites", 10, "Favorites", ItemsAsync)
        {
            Watch = Watch,
            KeepWhenEmpty = true,
            DragFormat = RowFormat,
            CanDrop = data => data.Contains(RowFormat) || data.Contains(StandardDataFormats.StorageItems),
            Drop = DropAsync,
        });
        app.Commands.Add(new Command("favorites.add", 40, "Add to Sidebar", async context =>
        {
            await FavoritesStore.For(context.Window.Services).AddAsync(Targets(context));
            context.Window.Model.Announce(context.PaneId); // the menu looks again
        })
        {
            Menu = new MenuPlacement("File", 5),
            When = context => FavoritesStore.For(context.Window.Services).Folders.Unpinned(Targets(context)).Count > 0,
        });
        app.Commands.Add(new Command("favorites.remove", 41, "Remove from Sidebar", async context =>
        {
            await FavoritesStore.For(context.Window.Services).RemoveAsync(Targets(context));
            context.Window.Model.Announce(context.PaneId);
        })
        {
            Menu = new MenuPlacement("File", 5),
            When = context => Targets(context).Any(FavoritesStore.For(context.Window.Services).Folders.Contains),
        });
        app.TestStates.Add(new TestStateContribution("favorites", 30, window =>
        {
            var store = FavoritesStore.For(window.Services);
            return new
            {
                items = store.Folders.Items.Select(i => new
                {
                    path = i.Path, title = i.Title, missing = store.Missing.Contains(i.Key), hasId = i.Id != null,
                }).ToList(),
            };
        }));
    }

    private static IReadOnlyList<string> Targets(CommandContext context) => PinTargets.Folders(context.Selection, context.Path);

    /// <summary>"Add to Sidebar" of a row elsewhere in the sidebar.</summary>
    internal static SidebarAction PinAction(WindowContext window, string path) =>
        new("pin", "Add to Sidebar", () => FavoritesStore.For(window.Services).AddAsync([path]));

    private static async Task<IReadOnlyList<SidebarItem>> ItemsAsync(WindowContext window)
    {
        var store = FavoritesStore.For(window.Services);
        await store.LoadedAsync();
        return store.Folders.Items.Select(pin =>
        {
            var missing = store.Missing.Contains(pin.Key);
            var remove = new SidebarAction("remove", "Remove from Sidebar", () => store.RemoveAsync([pin.Path]));
            return new SidebarItem(pin.Path, pin.Title)
            {
                IsDimmed = missing,
                ToolTip = missing ? $"{pin.Path} can’t be found" : null,
                Activate = missing ? () => AskAsync(window, pin) : null,
                Menu = [remove],
            };
        }).ToList();
    }

    private static async Task AskAsync(WindowContext window, PinnedFolder pin)
    {
        if (window.Root?.XamlRoot is not { } xamlRoot) return;
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme,
            Title = $"“{pin.Title}” can’t be found.",
            Content = "It may have been deleted, or its drive is not connected.",
            PrimaryButtonText = "Remove from Sidebar", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, "dialog");
        try
        {
            if (await dialog.ShowAsync() == ContentDialogResult.Primary)
                await FavoritesStore.For(window.Services).RemoveAsync([pin.Path]);
        }
        catch (System.Runtime.InteropServices.COMException) { } // another dialog is already up
    }

    /// <summary>Follows the store, and looks for the folders every two seconds while the window can be seen.</summary>
    private static void Watch(WindowContext window, Action reload)
    {
        var store = FavoritesStore.For(window.Services);
        store.Changed += reload;
        var timer = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread().CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(2);
        timer.Tick += (_, _) =>
        {
            if (window.Root?.XamlRoot?.ContentIslandEnvironment is { } island
                && AppWindow.GetFromWindowId(island.AppWindowId)?.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized })
                return;
            _ = store.RefreshAsync();
        };
        timer.Start();
        if (window.Root is { } root) root.Unloaded += (_, _) => { timer.Stop(); store.Changed -= reload; };
    }

    private static async Task DropAsync(WindowContext window, DataPackageView data, int slot)
    {
        var store = FavoritesStore.For(window.Services);
        if (data.Contains(RowFormat))
        {
            if (await data.GetDataAsync(RowFormat) is string pinned) await store.MoveAsync(pinned, slot);
            return;
        }
        var items = await data.GetStorageItemsAsync();
        // folders only: a file is no favourite
        await store.AddAsync(items.OfType<Windows.Storage.StorageFolder>().Select(f => f.Path).Where(p => p.Length > 0).ToList(), slot);
    }
}
