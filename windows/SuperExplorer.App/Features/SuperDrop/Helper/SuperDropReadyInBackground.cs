using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Helper;
using SuperExplorer.Shell.SuperDrop.Radio;

namespace SuperExplorer.App.Features.SuperDrop.Helper;

/// <summary>
/// "The map is ready before I open it" (w_59 · NB15, rule book §22), the app's half. <b>Only while BOTH switches are on</b> (receive when closed, and the Bluetooth
/// switch of the near lane) the app writes <c>signal-window.json</c>: the 12-byte tokens the signal keys will produce for the next three days, for this computer and for
/// each trusted one, and nothing else of the keys — so the login helper never opens the key file. With either switch off the window and the helper's cache are deleted
/// within a second and the helper is told. The window is written again at launch, at quit (before the lock is let go), on every change of a switch, of the trust lists or
/// of the keys, and every six hours.
/// <para>The near lane's centre is reached through three public facts only: its switch (<c>settings\superdrop-bluetooth.json</c>), the key file it keeps
/// (<c>superdrop\signal.json</c>, read here, never created: a missing own key means no window yet) and the trust lists. Nothing of theirs is called.</para>
/// </summary>
internal static class SuperDropReadyInBackground
{
    private static AppEnvironment? env;
    private static SuperDropJsonFiles? files;
    private static readonly List<FileSystemWatcher> Watchers = [];
    private static Timer? debounce, sixHours;
    private static readonly object Gate = new();

    public static int WindowWrites { get; private set; }
    public static int WindowRemovals { get; private set; }
    public static int WindowRows { get; private set; }
    public static string LastReason { get; private set; } = "";
    public static bool Wanted { get; private set; }

    private static string Folder => Path.Combine(env!.UserData, "superdrop");
    public static string WindowPath => Path.Combine(Folder, SuperDropSignalWindow.FileName);
    public static string CachePath => Path.Combine(Folder, SuperDropHelperCache.FileName);
    public static bool WindowExists => env is not null && File.Exists(WindowPath);

    public static void Begin(AppEnvironment environment)
    {
        env = environment;
        files = new SuperDropJsonFiles(environment.UserData);
        Watch(Path.Combine(environment.UserData, "settings"), "*.json");
        Watch(Folder, "signal.json");
        sixHours = new Timer(_ => Refresh("six hours"), null, TimeSpan.FromHours(6), TimeSpan.FromHours(6));
        Refresh("launch");
    }

    private static void Watch(string folder, string filter)
    {
        try
        {
            Directory.CreateDirectory(folder);
            var watcher = new FileSystemWatcher(folder, filter) { NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.CreationTime, EnableRaisingEvents = true };
            void Changed(object _, FileSystemEventArgs e)
            {
                var name = Path.GetFileNameWithoutExtension(e.Name ?? "");
                if (name is "superdrop-background" or SuperDropBluetoothSwitch.Name or SuperDropTrustStore.Name or "signal") Soon("change of " + name);
            }
            watcher.Created += Changed;
            watcher.Changed += Changed;
            watcher.Deleted += Changed;
            watcher.Renamed += (s, e) => Changed(s, e);
            lock (Gate) Watchers.Add(watcher);
        }
        catch (Exception e) when (e is IOException or ArgumentException or UnauthorizedAccessException) { }
    }

    /// <summary>One look soon (changes come in bursts; a write of ours must not make us write again).</summary>
    public static void Soon(string reason)
    {
        lock (Gate) { debounce?.Dispose(); debounce = new Timer(_ => Refresh(reason), null, 150, Timeout.Infinite); }
    }

    /// <summary>The switches say what is wanted: write the window, or delete what the helper could use.</summary>
    public static void Refresh(string reason)
    {
        if (env is null || files is null) return;
        lock (Gate)
        {
            LastReason = reason;
            var wanted = SuperDropAppHandOver.Switch.ReceiveWhenClosed && SuperDropBluetoothSwitch.IsOn(files);
            Wanted = wanted;
            try
            {
                if (!wanted)
                {
                    var had = File.Exists(WindowPath) || File.Exists(CachePath);
                    foreach (var path in new[] { WindowPath, CachePath }) if (File.Exists(path)) File.Delete(path);
                    if (had) { WindowRemovals++; SuperDropHandOverSignal.Post(env.UserData); }
                    return;
                }
                var key = new SuperDropSignalStore(new SuperDropSignalFile(Path.Combine(Folder, "signal.json"))).OwnIfAny();
                if (key is null) return; // the near lane has not made the key yet: it will, and the watcher says so
                var store = new SuperDropSignalStore(new SuperDropSignalFile(Path.Combine(Folder, "signal.json")));
                var book = new SuperDropTrustStore(files, readOnly: true).Book();
                var trusted = book.Trusted.Where(t => !book.IsBlocked(t.Id)).Select(t => t.Id.Text).ToHashSet(StringComparer.Ordinal);
                var window = SuperDropSignalWindow.Make(key, store.Held(), trusted, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0);
                var bytes = window.Encode();
                if (File.Exists(WindowPath) && SuperDropRadioFiles.ReadOwned(WindowPath, SuperDropSignalWindow.MaxBytes) is { } old && SuperDropSignalWindow.Parse(old) is SuperDropSignalWindow.ReadResult.Window same
                    && same.Value.From == window.From && SameRows(same.Value, window) && window.Written - same.Value.Written < 3600) return; // nothing new to say
                SuperDropRadioFiles.WriteOwnerOnly(WindowPath, bytes);
                WindowWrites++;
                WindowRows = window.Computers.Count + 1;
                SuperDropHandOverSignal.Post(env.UserData);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    private static bool SameRows(SuperDropSignalWindow a, SuperDropSignalWindow b) =>
        a.Own.Count == b.Own.Count && a.Own.Zip(b.Own).All(p => p.First.AsSpan().SequenceEqual(p.Second))
        && a.Computers.Count == b.Computers.Count
        && a.Computers.All(p => b.Computers.TryGetValue(p.Key, out var other) && other.Count == p.Value.Count && other.Zip(p.Value).All(t => t.First.AsSpan().SequenceEqual(t.Second)));

    /// <summary>At quit, before the lock goes: the window is current (or gone) when the helper takes over.</summary>
    public static void End() => Refresh("quit");

    /// <summary>What the helper saw while the app was closed (§22.4); nothing when the file is missing, damaged or another user's.</summary>
    public static SuperDropHelperCache ReadCache(string userData, double now)
    {
        var data = SuperDropRadioFiles.ReadOwned(Path.Combine(userData, "superdrop", SuperDropHelperCache.FileName), SuperDropHelperCache.MaxBytes);
        return SuperDropHelperCache.Parse(data, now);
    }
}
