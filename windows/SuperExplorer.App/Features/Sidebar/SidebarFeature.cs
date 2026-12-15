using SuperExplorer.App.Chrome;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Favorites;
using SuperExplorer.App.Model;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Sidebar;

/// <summary>Cloud folders and network locations (favourites and drives are features of their own).</summary>
public sealed class SidebarFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.SidebarSections.Add(new SidebarSectionContribution("sidebar.cloud", 20, "Cloud",
            window => PlacesAsync(window, () => SidebarSeams.CloudFolders(window.Services)))
        {
            IsOff = Services.PreferencesStore.SectionOff("sidebar.cloud"),
        });
        app.SidebarSections.Add(new SidebarSectionContribution("sidebar.network", 40, "Network",
            window => PlacesAsync(window, () => SidebarSeams.NetworkLocations(window.Services)))
        {
            IsOff = Services.PreferencesStore.SectionOff("sidebar.network"),
        });
        app.TestStates.Add(new TestStateContribution("sidebar", 20, SidebarBuilder.Describe));
    }

    private static async Task<IReadOnlyList<SidebarItem>> PlacesAsync(WindowContext window, Func<IReadOnlyList<Place>> places) =>
        (await Task.Run(places))
            .Select(p => new SidebarItem(p.Path, p.Title) { Menu = [FavoritesFeature.PinAction(window, p.Path)] })
            .ToList();
}
