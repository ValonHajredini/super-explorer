using SuperExplorer.App.Features.Sidebar;
using SuperExplorer.App.Features.Volumes;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Favorites;

/// <summary>
/// The app's one list of pinned folders (<c>settings\favorites.json</c>). The first run imports the Quick access pins (reading
/// only), then the list is ours. UI thread; the disk is asked off it.
/// </summary>
internal sealed class FavoritesStore
{
    private static FavoritesStore? shared;
    public static FavoritesStore For(AppServices services) => shared ??= new FavoritesStore(services);

    private readonly AppServices services;
    private readonly string path;
    private Task? loading;
    private bool refreshing, again;

    private FavoritesStore(AppServices services)
    {
        this.services = services;
        path = SettingsText.PathFor(services.Environment.UserData, "favorites");
        // a pin is found again by its folder id; a rename or move made in the app is looked up at once, not on the next round
        services.FollowMoves.Register("favorites", onMoves: (_, _) => _ = RefreshAsync(), onTrashed: (_, _) => _ = RefreshAsync());
    }

    public PinnedFolders Folders { get; private set; } = PinnedFolders.Empty;
    /// <summary>The keys of the pins that cannot be found.</summary>
    public IReadOnlySet<string> Missing { get; private set; } = new HashSet<string>();
    public event Action? Changed;

    public Task LoadedAsync() => loading ??= LoadAsync();

    private async Task LoadAsync()
    {
        var (exists, text) = await Task.Run(() => (File.Exists(path), SettingsText.Read(path)));
        if (PinnedFolders.FromJson(text) is { } saved) Folders = saved;
        else
        {
            var environment = services.Environment;
            var pins = exists ? [] : await SidebarSeams.QuickAccessAsync(services);
            var defaults = await Task.Run(() =>
            {
                // under SE_HOME the known folders are the ones inside it, never the user's real ones
                var real = !environment.HomeIsOverridden;
                return FavoriteSpec.Defaults(environment.Home,
                    real ? KnownPlaces.Desktop : null, real ? KnownPlaces.Documents : null, real ? KnownPlaces.Downloads : null);
            });
            Folders = PinnedFolders.FirstRun(environment.Home, pins, defaults);
            // a damaged file is not written over until the user changes something
            if (!exists) Save();
        }
        _ = RefreshAsync();
    }

    public async Task AddAsync(IReadOnlyList<string> paths, int? slot = null)
    {
        await LoadedAsync();
        Apply(Folders.Add(paths, slot));
        await RefreshAsync();
    }

    public async Task RemoveAsync(IEnumerable<string> paths)
    {
        await LoadedAsync();
        var next = Folders;
        foreach (var gone in paths) next = next.Remove(gone);
        Apply(next);
    }

    public async Task MoveAsync(string pinned, int slot)
    {
        await LoadedAsync();
        Apply(Folders.Move(pinned, slot));
    }

    private void Apply(PinnedFolders next)
    {
        if (ReferenceEquals(next, Folders)) return;
        Folders = next;
        Save();
        Changed?.Invoke();
    }

    // small, and rare: written in place, in order
    private void Save() => SettingsText.Write(path, Folders.ToJson());

    /// <summary>Looks for every pinned folder again: a renamed or moved one is followed, one that is gone is marked.</summary>
    public async Task RefreshAsync()
    {
        if (refreshing)
        {
            again = true;
            return;
        }
        refreshing = true;
        try
        {
            do
            {
                again = false;
                await LookAsync();
            }
            while (again);
        }
        finally { refreshing = false; }
    }

    private async Task LookAsync()
    {
        // a drive that is being ejected is not touched
        var pins = Folders.Items.Where(p => !VolumesStore.IsEjecting(p.Path)).ToList();
        var bin = services.TestRecycleBin;
        var found = await Task.Run(() => pins.ToDictionary(p => p.Key, p => PinResolver.Resolve(
            p, Directory.Exists, FolderIdentity.Of, FolderIdentity.PathOf, at => PinnedFolders.IsInRecycleBin(at, bin))));
        var (next, missing, changed) = Folders.Applying(found);
        if (!changed && missing.SetEquals(Missing)) return;
        Missing = missing;
        Folders = next;
        if (changed) Save();
        Changed?.Invoke();
    }
}
