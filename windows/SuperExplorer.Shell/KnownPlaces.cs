using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.UI.Shell;

namespace SuperExplorer.Shell;

/// <summary>Where the user's Desktop, Documents and Downloads really are (Windows lets them be moved; OneDrive moves them).</summary>
public static class KnownPlaces
{
    public static string? Desktop => Find(PInvoke.FOLDERID_Desktop);
    public static string? Documents => Find(PInvoke.FOLDERID_Documents);
    public static string? Downloads => Find(PInvoke.FOLDERID_Downloads);

    private static unsafe string? Find(Guid folder)
    {
        Windows.Win32.Foundation.PWSTR path = default;
        try
        {
            var result = PInvoke.SHGetKnownFolderPath(&folder, KNOWN_FOLDER_FLAG.KF_FLAG_DONT_VERIFY, default, &path);
            return result.Succeeded && path.Value != null ? PathUtil.Normalize(path.ToString()) : null;
        }
        finally
        {
            if (path.Value != null) PInvoke.CoTaskMemFree(path.Value);
        }
    }
}

/// <summary>One drive of the sidebar.</summary>
public sealed record DriveEntry(string Path, string Title, bool IsRemovable, bool IsNetwork);

public static class Drives
{
    /// <summary>
    /// The drives Windows has letters for, each under the name Explorer shows ("Local Disk (C:)"). Asks the system, so call it off
    /// the UI thread. A drive that is not ready (an empty card reader) is still listed: clicking it says why it cannot be opened.
    /// </summary>
    public static IReadOnlyList<DriveEntry> List()
    {
        var drives = new List<DriveEntry>();
        foreach (var drive in DriveInfo.GetDrives())
        {
            var root = PathUtil.Normalize(drive.Name);
            var title = ShellIcons.DisplayName(root) ?? root;
            drives.Add(new DriveEntry(root, title, drive.DriveType is DriveType.Removable or DriveType.CDRom, drive.DriveType == DriveType.Network));
        }
        return drives;
    }

    /// <summary>
    /// The test stand-in (<c>SE_VOLUMES_DIR</c>): every subfolder of <paramref name="folder"/> is a drive named after it, so a test
    /// never shows the developer's drives. An empty folder = no drives.
    /// </summary>
    public static IReadOnlyList<DriveEntry> ListFake(string folder)
    {
        var listing = DirectoryLister.List(folder);
        return ExplorerOrder.Sorted(listing.Entries.Where(e => e.IsDirectory), names: LogicalNameComparer.Instance)
            .Select(e => new DriveEntry(e.Path, e.Name, IsRemovable: true, IsNetwork: false)).ToList();
    }
}
