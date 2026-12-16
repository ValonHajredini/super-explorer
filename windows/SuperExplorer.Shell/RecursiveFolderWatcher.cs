using System.ComponentModel;
using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>
/// One recursive watch (<c>ReadDirectoryChangesW</c> through <see cref="FileSystemWatcher"/>) on a folder and everything below it.
/// <c>changed</c> hears the FOLDER something happened in (an entry came, went, was renamed or changed size), on a thread of the pool;
/// when the system lost events (a buffer overflow) it hears the root itself. Used for folder sizes (w_27): never watch a drive's root.
/// </summary>
public static class RecursiveFolderWatcher
{
    public static IDisposable? Watch(string root, Action<string> changed)
    {
        FileSystemWatcher? watcher = null;
        try
        {
            watcher = new FileSystemWatcher(PathUtil.ForApi(root))
            {
                IncludeSubdirectories = true,
                InternalBufferSize = 64 * 1024,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.Size,
            };
            void Report(string path)
            {
                // the extended prefix is the watcher's, not the app's spelling
                var plain = path.StartsWith(@"\\?\UNC\", StringComparison.Ordinal) ? @"\\" + path[8..]
                    : path.StartsWith(@"\\?\", StringComparison.Ordinal) ? path[4..] : path;
                changed(PathUtil.Parent(plain));
            }
            watcher.Created += (_, e) => Report(e.FullPath);
            watcher.Deleted += (_, e) => Report(e.FullPath);
            watcher.Changed += (_, e) => Report(e.FullPath);
            watcher.Renamed += (_, e) =>
            {
                Report(e.OldFullPath);
                Report(e.FullPath);
            };
            watcher.Error += (_, _) => changed(root);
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
