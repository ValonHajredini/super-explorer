using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Sidebar;

/// <summary>Home, Desktop, Documents, Downloads; then the drives.</summary>
public sealed class SidebarFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.SidebarSections.Add(new SidebarSectionContribution("sidebar.places", 10, null, PlacesAsync));
        app.SidebarSections.Add(new SidebarSectionContribution("sidebar.drives", 30, "Drives", DrivesAsync));
    }

    private static Task<IReadOnlyList<SidebarItem>> PlacesAsync(WindowContext window)
    {
        var environment = window.Services.Environment;
        return Task.Run<IReadOnlyList<SidebarItem>>(() =>
        {
            // under SE_HOME the known folders are the ones inside it, never the user's real ones
            var real = !environment.HomeIsOverridden;
            return FavoriteSpec.Defaults(environment.Home,
                    real ? KnownPlaces.Desktop : null, real ? KnownPlaces.Documents : null, real ? KnownPlaces.Downloads : null)
                .Select(f => new SidebarItem(f.Path, f.Title)).ToList();
        });
    }

    private static Task<IReadOnlyList<SidebarItem>> DrivesAsync(WindowContext window)
    {
        var fake = window.Services.Environment.VolumesDir;
        return Task.Run<IReadOnlyList<SidebarItem>>(() =>
            (fake != null ? Drives.ListFake(fake) : Drives.List()).Select(d => new SidebarItem(d.Path, d.Title)).ToList());
    }
}
