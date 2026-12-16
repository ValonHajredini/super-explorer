namespace SuperExplorer.Core;

public enum Appearance { Light, Dark }

/// <summary>
/// The environment variables Super Explorer honours — the same <c>SE_*</c> names as the Mac app, so dev runs and tests read alike.
/// Parsed from a plain dictionary so it is unit-testable.
/// </summary>
public sealed record AppEnvironment
{
    /// <summary><c>SE_START_PATH</c> — the folder the first window opens (default: home).</summary>
    public required string StartPath { get; init; }
    /// <summary><c>SE_HOME</c> — the folder the sidebar treats as home (default: the user's profile), so tests never show real folders.</summary>
    public required string Home { get; init; }
    /// <summary><c>SE_HOME</c> was given: Desktop / Documents / Downloads are the folders of that name inside it, not the user's real ones.</summary>
    public bool HomeIsOverridden { get; init; }
    /// <summary><c>SE_USER_DATA</c> — settings root (default <c>%LOCALAPPDATA%\Super Explorer</c>).</summary>
    public required string UserData { get; init; }
    /// <summary><c>SE_APPEARANCE</c> — <c>light</c> | <c>dark</c> pins the appearance; null follows Windows.</summary>
    public Appearance? Appearance { get; init; }
    /// <summary><c>SE_E2E=1</c> — test mode: the window shows without taking the focus, files are "opened" into the log only.</summary>
    public bool IsE2E { get; init; }
    /// <summary><c>SE_E2E_SOCKET</c> — the name of the named pipe the test driver listens on.</summary>
    public string? E2ESocketPath { get; init; }
    /// <summary>
    /// <c>SE_VOLUMES_DIR</c> — <b>only with <c>SE_E2E=1</c></b>: the sidebar lists this folder's subfolders as the drives instead of
    /// the real ones, so a test never shows the developer's drives. Null otherwise.
    /// </summary>
    public string? VolumesDir { get; init; }

    /// <summary>
    /// <c>SE_TRASH_DIR</c> — <b>only with <c>SE_E2E=1</c></b> (default <c>&lt;user data&gt;\RecycleBin</c>): the folder "delete" moves items
    /// into instead of the real Recycle Bin. Null = the real one.
    /// </summary>
    public string? RecycleBinDir { get; init; }
    /// <summary>
    /// <b>Only with <c>SE_E2E=1</c></b>: the file that stands in for the clipboard (<c>&lt;user data&gt;\clipboard.json</c>), so a test never
    /// reads or writes the developer's clipboard. Null = the system's.
    /// </summary>
    public string? ClipboardFile { get; init; }
    /// <summary>
    /// <c>SE_COPY_THROTTLE_MS</c> — <b>only with <c>SE_E2E=1</c></b>: a copy pauses this long after every 256 KiB, so a test can watch and
    /// cancel one of a few megabytes.
    /// </summary>
    public int CopyThrottleMilliseconds { get; init; }

    /// <summary>
    /// <c>SE_SEARCH_ROOT</c> — <b>only with <c>SE_E2E=1</c></b>: "This PC" searches this folder with the folder walk instead of asking the
    /// Windows Search index, so a test never shows the developer's files. Null = the real index.
    /// </summary>
    public string? SearchRoot { get; init; }

    /// <summary>
    /// <b>Only with <c>SE_E2E=1</c></b> (<c>&lt;user data&gt;\e2e-registry.json</c>): the file that stands in for the registry keys the
    /// folder handler writes, so a test never reads or writes the real registry. Null = the real one.
    /// </summary>
    public string? RegistryFile { get; init; }
    /// <summary><c>SE_ALT_DOWN=1</c> — <b>only with <c>SE_E2E=1</c></b>: the launch counts as made with Alt held; null = ask the keyboard.</summary>
    public bool? AltDownOverride { get; init; }
    /// <summary>
    /// <b>Only with <c>SE_E2E=1</c></b> (<c>&lt;user data&gt;\e2e-explorer.log</c>): where "give this to Explorer" writes a line instead of
    /// starting <c>explorer.exe</c>. Null = Explorer is really started.
    /// </summary>
    public string? ExplorerLog { get; init; }
    /// <summary>
    /// <b>Only with <c>SE_E2E=1</c></b> (<c>&lt;user data&gt;\e2e-startup.json</c>): the file that stands in for the per-user "Run" key of
    /// "Start at sign-in", so a test never writes the real one. Null = the real key.
    /// </summary>
    public string? StartupFile { get; init; }

    /// <summary>
    /// <c>SE_VANISHED_SETTLE_MS</c> — <b>only with <c>SE_E2E=1</c></b>: how long a folder that lists as gone is left alone before its
    /// panes step away (default <see cref="VanishedFolder.SettleMilliseconds"/>); a long value freezes the "no longer exists" state.
    /// </summary>
    public int VanishedSettleMilliseconds { get; init; } = VanishedFolder.SettleMilliseconds;

    /// <summary>
    /// <c>SE_LAUNCHER_DEFAULTS</c> — <b>only with <c>SE_E2E=1</c></b>: the launcher bar's default apps are these candidate ids (comma-separated,
    /// <c>terminal,vscode</c>) as if they were installed, instead of the apps found on this PC, so no screenshot shows the developer's own
    /// apps. <c>installed</c> asks the real detection; null = the real detection.
    /// </summary>
    public IReadOnlyList<string>? LauncherDefaults { get; init; }

    /// <summary>
    /// A build without test seams (a release build) ignores every <c>SE_*</c> variable: a stray export, or <c>setx</c>, must never
    /// start the test driver or move where a user's files go.
    /// </summary>
    public static IReadOnlyDictionary<string, string> Honoured(IReadOnlyDictionary<string, string> variables, bool testSeams) =>
        testSeams
            ? variables
            : variables.Where(v => !v.Key.StartsWith("SE_", StringComparison.OrdinalIgnoreCase))
                .ToDictionary(v => v.Key, v => v.Value, StringComparer.OrdinalIgnoreCase);

    public static AppEnvironment From(IReadOnlyDictionary<string, string> variables, string realHome, string localAppData)
    {
        string? NonEmpty(string key) => variables.TryGetValue(key, out var value) && !string.IsNullOrWhiteSpace(value) ? value : null;
        var isE2E = NonEmpty("SE_E2E") == "1";
        var homeOverride = NonEmpty("SE_HOME");
        var home = PathUtil.Normalize(homeOverride ?? realHome);
        var userData = PathUtil.Normalize(NonEmpty("SE_USER_DATA") ?? PathUtil.Combine(localAppData, AppInfo.Name));
        return new AppEnvironment
        {
            Home = home,
            HomeIsOverridden = homeOverride != null,
            StartPath = NonEmpty("SE_START_PATH") is { } start ? PathUtil.Normalize(start) : home,
            UserData = userData,
            Appearance = NonEmpty("SE_APPEARANCE")?.Trim().ToLowerInvariant() switch
            {
                "light" => Core.Appearance.Light,
                "dark" => Core.Appearance.Dark,
                _ => null,
            },
            IsE2E = isE2E,
            E2ESocketPath = isE2E ? NonEmpty("SE_E2E_SOCKET") : null, // no driver without SE_E2E=1
            RecycleBinDir = isE2E ? PathUtil.Normalize(NonEmpty("SE_TRASH_DIR") ?? PathUtil.Combine(userData, "RecycleBin")) : null,
            ClipboardFile = isE2E ? PathUtil.Combine(userData, "clipboard.json") : null,
            RegistryFile = isE2E ? PathUtil.Combine(userData, "e2e-registry.json") : null,
            AltDownOverride = isE2E && NonEmpty("SE_ALT_DOWN") is { } alt ? alt == "1" : null,
            StartupFile = isE2E ? PathUtil.Combine(userData, "e2e-startup.json") : null,
            ExplorerLog = isE2E ? PathUtil.Combine(userData, "e2e-explorer.log") : null,
            CopyThrottleMilliseconds = isE2E && int.TryParse(NonEmpty("SE_COPY_THROTTLE_MS"), out var throttle) ? Math.Max(0, throttle) : 0,
            // outside e2e the variable is ignored: a stray export must never hide a real user's drives
            SearchRoot = isE2E && NonEmpty("SE_SEARCH_ROOT") is { } searchRoot ? PathUtil.Normalize(searchRoot) : null,
            VanishedSettleMilliseconds = isE2E && int.TryParse(NonEmpty("SE_VANISHED_SETTLE_MS"), out var settle)
                ? Math.Max(0, settle) : VanishedFolder.SettleMilliseconds,
            LauncherDefaults = isE2E && NonEmpty("SE_LAUNCHER_DEFAULTS") is { } launcher && !launcher.Trim().Equals("installed", StringComparison.OrdinalIgnoreCase)
                ? launcher.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries) : null,
            VolumesDir = isE2E && NonEmpty("SE_VOLUMES_DIR") is { } volumes ? PathUtil.Normalize(volumes) : null,
        };
    }

    /// <summary>
    /// From the process's own environment. Without <paramref name="testSeams"/> every <c>SE_*</c> variable is also removed from the
    /// process, before anything else can read it.
    /// </summary>
    public static AppEnvironment FromProcess(bool testSeams)
    {
        var variables = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (System.Collections.DictionaryEntry pair in Environment.GetEnvironmentVariables())
            if (pair.Key is string key && key.StartsWith("SE_", StringComparison.OrdinalIgnoreCase) && pair.Value is string value)
                variables[key] = value;
        if (!testSeams)
            foreach (var key in variables.Keys) Environment.SetEnvironmentVariable(key, null);
        return From(
            Honoured(variables, testSeams),
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData));
    }
}
