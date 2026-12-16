using Microsoft.Win32;
using SuperExplorer.Core;
using Windows.Win32;

namespace SuperExplorer.Shell;

/// <summary>A folder the sidebar lists that the user did not pin: a network location, a cloud folder.</summary>
public sealed record Place(string Path, string Title);

/// <summary>What the sidebar reads of the user's Windows. Everything here only READS. Blocking: call off the UI thread.</summary>
public static class SidebarSources
{
    private const string QuickAccessFolder = "shell:::{679f85cb-0220-4080-b29b-5540cc05aab6}";

    /// <summary>
    /// The folders the user pinned to Quick access, in Explorer's order (not the "frequent" ones it adds by itself). Runs on a
    /// thread of its own, as the shell wants. Empty when the shell cannot say.
    /// </summary>
    public static Task<IReadOnlyList<string>> QuickAccessPinsAsync()
    {
        var done = new TaskCompletionSource<IReadOnlyList<string>>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            var pins = new List<string>();
            try
            {
                dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application", throwOnError: true)!)!;
                foreach (dynamic item in shell.Namespace(QuickAccessFolder).Items())
                {
                    if (item.ExtendedProperty("System.Home.IsPinned") is true && item.IsFolder && item.IsFileSystem)
                        pins.Add(PathUtil.Normalize((string)item.Path));
                }
            }
            catch (Exception) { pins.Clear(); } // a shell that cannot be asked costs the import, never the app
            done.SetResult(pins);
        }) { IsBackground = true, Name = "SuperExplorer quick access" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return done.Task;
    }

    /// <summary>
    /// Explorer's "network locations": each is a folder with a <c>target.lnk</c> (or a lone shortcut) in the user's Network
    /// Shortcuts. The target is not touched, so a server that is off costs nothing here.
    /// </summary>
    public static IReadOnlyList<Place> NetworkLocations(string? folder = null)
    {
        folder ??= System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), @"Microsoft\Windows\Network Shortcuts");
        var places = new List<Place>();
        try
        {
            if (!Directory.Exists(folder)) return places;
            foreach (var entry in new DirectoryInfo(folder).EnumerateFileSystemInfos())
            {
                var link = entry is DirectoryInfo directory
                    ? System.IO.Path.Combine(directory.FullName, "target.lnk")
                    : entry.Extension.Equals(".lnk", StringComparison.OrdinalIgnoreCase) ? entry.FullName : null;
                if (link == null || !File.Exists(link) || ShellLinks.ReadShortcut(link) is not { Length: > 0 } target) continue;
                var path = PathUtil.Normalize(target);
                if (PathUtil.RootOf(path).Length == 0) continue; // a web address is no folder
                places.Add(new Place(path, entry is DirectoryInfo ? entry.Name : System.IO.Path.GetFileNameWithoutExtension(entry.Name)));
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        return places.OrderBy(p => p.Title, LogicalNameComparer.Instance).ToList();
    }

    /// <summary>The user's synced folders: OneDrive (personal and work) and whatever else registered as a cloud sync root.</summary>
    public static IReadOnlyList<Place> CloudFolders()
    {
        var found = new List<string?>
        {
            Environment.GetEnvironmentVariable("OneDriveConsumer"),
            Environment.GetEnvironmentVariable("OneDriveCommercial"),
            Environment.GetEnvironmentVariable("OneDrive"),
        };
        try
        {
            var sid = System.Security.Principal.WindowsIdentity.GetCurrent().User?.Value;
            using var roots = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\SyncRootManager");
            foreach (var name in roots?.GetSubKeyNames() ?? [])
            {
                if (sid == null || !name.Contains(sid, StringComparison.OrdinalIgnoreCase)) continue;
                using var users = roots!.OpenSubKey(name + @"\UserSyncRoots");
                found.Add(users?.GetValue(sid) as string);
            }
        }
        catch (Exception error) when (error is System.Security.SecurityException or IOException or UnauthorizedAccessException) { }
        return Folders(found);
    }

    /// <summary>Those of the paths that are folders here, once each, named as the folder.</summary>
    public static IReadOnlyList<Place> Folders(IEnumerable<string?> paths) =>
        paths.Where(p => !string.IsNullOrWhiteSpace(p)).Select(p => PathUtil.Normalize(p!))
            .Distinct(PathUtil.Comparer).Where(Directory.Exists).Select(p => new Place(p, PathUtil.Name(p))).ToList();
}

/// <summary>A drive's room.</summary>
public static class DiskSpace
{
    /// <summary>Free (to this user) and total bytes of the drive or share <paramref name="path"/> is on; null when it cannot say.</summary>
    public static unsafe (long Free, long Total)? Of(string path)
    {
        ulong free = 0, total = 0;
        fixed (char* p = PathUtil.ForApi(path))
        {
            if (!PInvoke.GetDiskFreeSpaceEx(p, &free, &total, null)) return null;
        }
        return ((long)free, (long)total);
    }
}
