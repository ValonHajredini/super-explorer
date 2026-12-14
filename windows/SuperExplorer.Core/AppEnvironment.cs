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
    /// <summary><c>SE_E2E_SOCKET</c> — where the test driver listens (w_03).</summary>
    public string? E2ESocketPath { get; init; }
    /// <summary>
    /// <c>SE_VOLUMES_DIR</c> — <b>only with <c>SE_E2E=1</c></b>: the sidebar lists this folder's subfolders as the drives instead of
    /// the real ones, so a test never shows the developer's drives. Null otherwise.
    /// </summary>
    public string? VolumesDir { get; init; }

    public static AppEnvironment From(IReadOnlyDictionary<string, string> variables, string realHome, string localAppData)
    {
        string? NonEmpty(string key) => variables.TryGetValue(key, out var value) && !string.IsNullOrWhiteSpace(value) ? value : null;
        var isE2E = NonEmpty("SE_E2E") == "1";
        var homeOverride = NonEmpty("SE_HOME");
        var home = PathUtil.Normalize(homeOverride ?? realHome);
        return new AppEnvironment
        {
            Home = home,
            HomeIsOverridden = homeOverride != null,
            StartPath = NonEmpty("SE_START_PATH") is { } start ? PathUtil.Normalize(start) : home,
            UserData = PathUtil.Normalize(NonEmpty("SE_USER_DATA") ?? PathUtil.Combine(localAppData, AppInfo.Name)),
            Appearance = NonEmpty("SE_APPEARANCE")?.Trim().ToLowerInvariant() switch
            {
                "light" => Core.Appearance.Light,
                "dark" => Core.Appearance.Dark,
                _ => null,
            },
            IsE2E = isE2E,
            E2ESocketPath = NonEmpty("SE_E2E_SOCKET"),
            // outside e2e the variable is ignored: a stray export must never hide a real user's drives
            VolumesDir = isE2E && NonEmpty("SE_VOLUMES_DIR") is { } volumes ? PathUtil.Normalize(volumes) : null,
        };
    }

    /// <summary>From the process's own environment.</summary>
    public static AppEnvironment FromProcess()
    {
        var variables = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (System.Collections.DictionaryEntry pair in Environment.GetEnvironmentVariables())
            if (pair.Key is string key && key.StartsWith("SE_", StringComparison.OrdinalIgnoreCase) && pair.Value is string value)
                variables[key] = value;
        return From(
            variables,
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData));
    }
}
