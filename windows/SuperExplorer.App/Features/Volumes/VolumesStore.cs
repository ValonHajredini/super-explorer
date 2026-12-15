using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Volumes;

/// <summary>
/// The app's one list of drives. UI thread; the system is asked off it. Under <c>SE_VOLUMES_DIR</c> that folder's subfolders are
/// the drives (a marker file <c>.fixed</c> or <c>.network</c> says which kind; <c>.capacity</c> holds "free total" in bytes;
/// <c>.busy</c> refuses to be ejected) and no real drive is ever listed or ejected.
/// </summary>
internal sealed class VolumesStore
{
    private static VolumesStore? shared;
    public static VolumesStore For(AppServices services) => shared ??= new VolumesStore(services);

    private static string? ejecting;
    /// <summary>Is <paramref name="path"/> on a drive that is being ejected? Nothing should open it then.</summary>
    public static bool IsEjecting(string path) => ejecting != null && (PathUtil.Same(path, ejecting) || PathUtil.IsInside(path, ejecting));

    private readonly AppServices services;
    private readonly string? fake;
    private readonly HashSet<string> ejected = new(PathUtil.Comparer);
    private readonly List<WindowContext> windows = [];
    private IDisposable? watch;
    private int ticket;

    private VolumesStore(AppServices services)
    {
        this.services = services;
        fake = services.Environment.VolumesDir;
    }

    public IReadOnlyList<VolumeInfo> Volumes { get; private set; } = [];
    /// <summary>The fake drives that were "ejected" (tests).</summary>
    public List<string> Ejects { get; } = [];
    /// <summary>How often Windows said a device came or went.</summary>
    public int DeviceChangeCount { get; private set; }
    public bool IsFake => fake != null;
    public event Action? Changed;

    /// <summary>A window whose panes are moved off a drive before it is ejected.</summary>
    public void Attach(WindowContext window)
    {
        if (!windows.Contains(window)) windows.Add(window);
        // plugging a fake drive in or out: making or removing a folder there
        if (fake != null && watch == null && SynchronizationContext.Current is { } ui)
            watch = new FolderWatcher().Watch(fake, _ => ui.Post(_ => _ = RefreshAsync(), null));
    }

    public void Detach(WindowContext window) => windows.Remove(window);
    /// <summary>The tabs whose panes an eject would move.</summary>
    public int AttachedCount => windows.Count;

    public void DeviceChanged()
    {
        DeviceChangeCount++;
        _ = RefreshAsync();
    }

    public async Task RefreshAsync()
    {
        var mine = ++ticket;
        var gone = ejected.ToHashSet(PathUtil.Comparer);
        var list = await Task.Run(() => fake != null ? ListFake(fake, gone) : ListReal());
        if (mine != ticket || list.SequenceEqual(Volumes)) return;
        Volumes = list;
        Changed?.Invoke();
    }

    private static IReadOnlyList<VolumeInfo> ListReal() => VolumeList.Sorted(Drives.List().Select(d => new VolumeInfo(
        d.Path, d.Title, d.IsRemovable ? VolumeKind.Removable : d.IsNetwork ? VolumeKind.Network : VolumeKind.Fixed)));

    private static IReadOnlyList<VolumeInfo> ListFake(string folder, HashSet<string> gone) =>
        VolumeList.Sorted(Drives.ListFake(folder).Where(d => !gone.Contains(d.Path)).Select(d => new VolumeInfo(d.Path, d.Title,
            File.Exists(PathUtil.Combine(d.Path, ".fixed")) ? VolumeKind.Fixed
            : File.Exists(PathUtil.Combine(d.Path, ".network")) ? VolumeKind.Network : VolumeKind.Removable)));

    /// <summary>The drive or share of a path; null when there is none to speak of.</summary>
    public VolumeInfo? VolumeOf(string path)
    {
        if (VolumeList.For(path, Volumes) is { } volume) return volume;
        var root = PathUtil.RootOf(path);
        return fake == null && root.StartsWith(@"\\", StringComparison.Ordinal) ? new VolumeInfo(root, root, VolumeKind.Network) : null;
    }

    /// <summary>Free and total bytes. Blocking.</summary>
    public (long Free, long Total)? Capacity(VolumeInfo volume)
    {
        if (fake == null) return DiskSpace.Of(volume.Path);
        var parts = SettingsText.Read(PathUtil.Combine(volume.Path, ".capacity"))?.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return parts is [var free, var total] && long.TryParse(free, out var f) && long.TryParse(total.Trim(), out var t) ? (f, t) : null;
    }

    /// <summary>
    /// Takes every pane off the drive, lets go of its watches (a watched folder holds it), then asks Windows to eject it.
    /// </summary>
    public async Task EjectAsync(WindowContext from, VolumeInfo volume)
    {
        if (ejecting != null || !volume.CanEject) return;
        ejecting = volume.Path;
        var done = false;
        try
        {
            var home = services.Environment.Home;
            // somewhere that is not on the drive being taken out
            if (volume.Contains(home)) home = PathUtil.Normalize(Path.GetPathRoot(Environment.SystemDirectory)!);
            foreach (var window in windows.ToList())
                foreach (var pane in window.Model.State.Tabs.SelectMany(t => t.Panes).Where(p => volume.Contains(p.Path)).ToList())
                    await window.Model.NavigateAsync(pane.Id, home);
            await FolderSize.FolderSizeStore.For(services).ReleaseUnderAsync(volume.Path);
            await services.Directories.WhenClosedAsync();
            if (fake != null)
            {
                done = !await Task.Run(() => File.Exists(PathUtil.Combine(volume.Path, ".busy")));
                if (done)
                {
                    Ejects.Add(volume.Path);
                    ejected.Add(volume.Path);
                }
            }
            else done = await DriveEject.EjectAsync(volume.Path);
        }
        finally { ejecting = null; }
        await RefreshAsync();
        if (done) return;
        var (title, message) = EjectFailure.For(volume.Title);
        await from.TellAsync(title, message);
    }
}
