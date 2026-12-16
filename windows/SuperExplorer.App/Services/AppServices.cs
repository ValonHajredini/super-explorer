using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Services;

/// <summary>What the whole app shares: the environment, the log, the lister, icons, opening files.</summary>
public sealed class AppServices(AppEnvironment environment)
{
    public AppEnvironment Environment { get; } = environment;
    public AppLog Log { get; } = new(environment.IsE2E ? Path.Combine(environment.UserData, "app.log") : null);
    /// <summary>The choices made in Settings.</summary>
    public PreferencesStore Preferences { get; } = new(environment.UserData);
    /// <summary>"Start at sign-in": the real current-user Run key in a normal run, a file under <c>SE_E2E=1</c> (never the real key in a test).</summary>
    public IStartupRegistration Startup { get; } =
        environment.StartupFile is { } file ? new FileStartupRegistration(file)
        : environment.IsE2E ? new FileStartupRegistration(Path.Combine(environment.UserData, "e2e-startup.json"))
        : new RunKeyStartup();
    /// <summary>One listing per folder, shared by every pane and followed while one shows it.</summary>
    public DirectoryStore Directories { get; } = new(new DirectoryLister(), new FolderWatcher());
    public IconImages Icons { get; } = new();
    /// <summary>The files that were cut or copied: the system's clipboard, or under e2e a private file.</summary>
    public IFileClipboard Clipboard { get; } =
        environment.ClipboardFile is { } file ? new FileBackedClipboard(file)
        : environment.IsE2E ? new MemoryClipboard() : new SystemClipboard();
    /// <summary>Every file operation ends here: undo and "follow moved folders" are built on it.</summary>
    public FileJournal Journal { get; } = new();
    /// <summary>What every store that keeps a path registers with to follow a moved or renamed folder (the journal, told to each).</summary>
    public FollowMoves FollowMoves { get; } = new();
    /// <summary>Where "delete" moves items instead of the Recycle Bin (e2e only); null = the real Recycle Bin.</summary>
    public string? TestRecycleBin => Environment.RecycleBinDir;
    /// <summary>The files asked to be opened, oldest first.</summary>
    public List<string> Opened { get; } = [];

    /// <summary>Opens a file in its default app; null, or why not. Under e2e nothing is started: the log says what would have been.</summary>
    public async Task<string?> OpenFileAsync(string path)
    {
        Log.Write($"open {path}");
        Opened.Add(path);
        if (Environment.IsE2E) return null;
        return await Task.Run(() => FileOpener.Open(path));
    }
}
