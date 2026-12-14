using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Services;

/// <summary>What the whole app shares: the environment, the log, the lister, icons, opening files.</summary>
public sealed class AppServices(AppEnvironment environment)
{
    public AppEnvironment Environment { get; } = environment;
    public AppLog Log { get; } = new(environment.IsE2E ? Path.Combine(environment.UserData, "app.log") : null);
    /// <summary>One listing per folder, shared by every pane and followed while one shows it.</summary>
    public DirectoryStore Directories { get; } = new(new DirectoryLister(), new FolderWatcher());
    public IconImages Icons { get; } = new();

    /// <summary>Opens a file in its default app; null, or why not. Under e2e nothing is started: the log says what would have been.</summary>
    public async Task<string?> OpenFileAsync(string path)
    {
        Log.Write($"open {path}");
        if (Environment.IsE2E) return null;
        return await Task.Run(() => FileOpener.Open(path));
    }
}
