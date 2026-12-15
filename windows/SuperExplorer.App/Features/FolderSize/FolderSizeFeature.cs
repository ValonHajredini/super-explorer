using System.Runtime.CompilerServices;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Features.StatusBar;
using SuperExplorer.App.Features.Volumes;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.FolderSize;

/// <summary>
/// Folder sizes (w_27): measured in the background and kept current, shown in the details list's Size column (View ▸ Show folder
/// sizes), in the status bar's selection total and under the sidebar's disk card. The store walks (one walker, three at a time), the
/// per-window demand says which folders matter, the seams carry the numbers to the places that draw them.
/// </summary>
public sealed class FolderSizeFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, FolderSizeDemand> Demands = [];
    private static readonly ConditionalWeakTable<WindowContext, FolderSizeCard> Cards = [];

    public override void Register(AppRegistry app)
    {
        app.Overlays.Add(new OverlayContribution("folder-size.host", 40, window =>
        {
            var store = FolderSizeStore.For(window.Services);
            Demands.Add(window, new FolderSizeDemand(window, store));
            // the two numbers' consumers that live outside this folder
            StatusBarSeams.FolderSizes = path => store.Bytes(path);
            store.Changed += () =>
            {
                StatusBarSeams.RaiseFolderSizesChanged();
                ListSizeSeam.RaiseChanged();
            };
            store.ShowChanged += ListSizeSeam.RaiseChanged;
            ListSizeSeam.FolderCell = entry => Cell(store, entry);
            return null;
        }));
        DiskCardSeams.Footers.Add(window =>
        {
            var card = new FolderSizeCard(window);
            Cards.AddOrUpdate(window, card);
            return card;
        });

        app.Commands.Add(new Command("view.show-folder-sizes", 25, "Show folder sizes", context =>
        {
            var store = FolderSizeStore.For(context.Window.Services);
            store.SetShowInList(!store.ShowInList);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+alt+s"),
            Menu = new MenuPlacement("View", 0),
            Checked = context => FolderSizeStore.For(context.Window.Services).ShowInList,
        });
        // "Calculate" on the disk card: the folder the card names, a drive's root included
        app.Commands.Add(new Command("folder-size.calculate", 26, "Calculate folder size", context =>
        {
            var one = context.Selection.Count == 1 ? context.Selection[0] : null;
            FolderSizeStore.For(context.Window.Services).Calculate(FolderSizePolicy.TargetOf(context.Path, one).Path);
            return Task.CompletedTask;
        }));

        app.TestStates.Add(new TestStateContribution("folder-size", 85, window =>
        {
            var store = FolderSizeStore.For(window.Services);
            var cells = new List<object>();
            foreach (var pane in window.Model.State.ActiveTab.Panes)
            {
                if (DetailsListView.Visible(pane.Id) is not { } view) continue;
                for (var i = Math.Max(0, view.First); i <= view.Last && i < view.Listed.Count; i++)
                    if (view.Listed[i].IsDirectory) cells.Add(new { path = view.Listed[i].Path, text = Cell(store, view.Listed[i]) });
            }
            return new
            {
                store = store.Describe(),
                diskCard = Cards.TryGetValue(window, out var card) ? card.Describe() : null,
                cells,
                resorts = Demands.TryGetValue(window, out var demand) ? demand.Resorts : 0,
            };
        }));
        app.TestCommands.Add(new TestCommandContribution("folder-size.test.hold-walks", 10, (window, _) =>
        {
            FolderSizeStore.For(window.Services).Hold();
            return Task.FromResult<object?>(new { ok = true });
        }));
        app.TestCommands.Add(new TestCommandContribution("folder-size.test.release-walks", 11, (window, _) =>
        {
            FolderSizeStore.For(window.Services).Release();
            return Task.FromResult<object?>(new { ok = true });
        }));
    }

    /// <summary>A folder's Size cell: null (plain) while the setting is off, "Calculating…" until its walk answered, then the size.</summary>
    private static string? Cell(FolderSizeStore store, FileEntry entry)
    {
        if (!store.ShowInList || !entry.HasMeasurableSize) return null;
        if (store.IsManualOnly(entry.Path)) return null;
        if (store.Result(entry.Path) is { } result) return FolderSizeText.ListCell(result);
        return store.IsWanted(entry.Path) ? FolderSizeText.CalculatingSoFar(store.SoFar(entry.Path)) : FolderSizeText.Calculating;
    }
}
