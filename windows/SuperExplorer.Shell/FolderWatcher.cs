using System.ComponentModel;
using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>
/// Watches one folder's direct content with <c>ReadDirectoryChangesW</c> (.NET's <see cref="FileSystemWatcher"/> is that call).
/// Changes are only a signal to list again, so a full buffer loses nothing. The open handle does not keep the folder itself from
/// being renamed or deleted, but it does keep a folder ABOVE it from being renamed, and a removable drive from being ejected,
/// for as long as the folder is shown.
/// </summary>
public sealed class FolderWatcher : IFolderWatcher
{
    public IDisposable? Watch(string folder, Action<bool> changed)
    {
        FileSystemWatcher? watcher = null;
        try
        {
            watcher = new FileSystemWatcher(PathUtil.ForApi(folder))
            {
                InternalBufferSize = 64 * 1024, // the most a network share takes
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.Size |
                               NotifyFilters.LastWrite | NotifyFilters.CreationTime | NotifyFilters.Attributes,
            };
            watcher.Created += (_, _) => changed(false);
            watcher.Deleted += (_, _) => changed(false);
            watcher.Changed += (_, _) => changed(false);
            watcher.Renamed += (_, _) => changed(false);
            watcher.Error += (_, e) => changed(e.GetException() is not InternalBufferOverflowException);
            watcher.EnableRaisingEvents = true;
            return watcher;
        }
        catch (Exception error) when (error is ArgumentException or IOException or UnauthorizedAccessException or Win32Exception)
        {
            watcher?.Dispose();
            return null;
        }
    }
}
