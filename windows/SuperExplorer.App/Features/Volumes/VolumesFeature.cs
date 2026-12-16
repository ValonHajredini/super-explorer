using System.Runtime.CompilerServices;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Favorites;
using SuperExplorer.App.Model;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Volumes;

/// <summary>"This PC": the drives, eject, and the disk card.</summary>
public sealed class VolumesFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, DiskCard> Cards = [];

    public override void Register(AppRegistry app)
    {
        app.SidebarSections.Add(new SidebarSectionContribution("sidebar.this-pc", 30, "This PC", ItemsAsync)
        {
            IsOff = Services.PreferencesStore.SectionOff("sidebar.this-pc"),
            Watch = (window, reload) =>
            {
                var store = VolumesStore.For(window.Services);
                store.Changed += reload;
                window.WhenClosed(() => store.Changed -= reload);
            },
        });
        app.SidebarFooters.Add(new SidebarFooterContribution("volumes.disk-card", 10, window =>
        {
            var card = new DiskCard(window);
            Cards.AddOrUpdate(window, card);
            return card.Element;
        }));
        app.Commands.Add(new Command("volumes.eject", 45, "Eject", context =>
        {
            var store = VolumesStore.For(context.Window.Services);
            return store.VolumeOf(context.Path) is { } volume ? store.EjectAsync(context.Window, volume) : Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("File", 5),
            When = context => VolumesStore.For(context.Window.Services).VolumeOf(context.Path) is { CanEject: true },
        });
        app.TestStates.Add(new TestStateContribution("volumes", 31, window =>
        {
            var store = VolumesStore.For(window.Services);
            return new
            {
                drives = store.Volumes.Select(v => new
                {
                    path = v.Path, title = v.Title, kind = v.Kind.ToString().ToLowerInvariant(), eject = v.CanEject,
                }).ToList(),
                disk = Cards.TryGetValue(window, out var card) ? card.Describe() : null,
                ejects = store.Ejects,
                attached = store.AttachedCount,
                deviceChanges = store.DeviceChangeCount,
                fake = store.IsFake,
            };
        }));
        app.TestCommands.Add(new TestCommandContribution("volumes.e2e-device-change", 31, (window, _) =>
        {
            if (window.Root?.XamlRoot?.ContentIslandEnvironment is { } island)
                DeviceChanges.Pretend(Microsoft.UI.Win32Interop.GetWindowFromWindowId(island.AppWindowId));
            return Task.FromResult<object?>(true);
        }));
    }

    private static Task<IReadOnlyList<SidebarItem>> ItemsAsync(WindowContext window)
    {
        var store = VolumesStore.For(window.Services);
        return Task.FromResult<IReadOnlyList<SidebarItem>>(store.Volumes.Select(volume =>
        {
            var item = new SidebarItem(volume.Path, volume.Title) { Menu = [FavoritesFeature.PinAction(window, volume.Path)] };
            if (!volume.CanEject) return item;
            var eject = new SidebarAction("eject", "Eject " + volume.Title, () => store.EjectAsync(window, volume)) { Glyph = "⏏" };
            return item with { Button = eject, Menu = [eject with { Title = "Eject" }, .. item.Menu] };
        }).ToList());
    }
}
