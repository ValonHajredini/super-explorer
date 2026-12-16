using System.Security;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.DefaultFileManager;

/// <summary>
/// "Open folders in Super Explorer" for the whole app: reads the real state (never remembers it) and switches it, through the
/// registry the app was given — the real current-user registry in a normal run, a file under <c>SE_E2E=1</c>.
/// </summary>
public sealed class FolderHandlerSetting
{
    private static FolderHandlerSetting? shared;

    public IRegistryStore Registry { get; }
    private readonly string exe;
    public bool UsesFileStandIn { get; }

    // for the test state
    public int Reads { get; private set; }
    public int Writes { get; private set; }
    public IReadOnlyList<string> LastSkipped { get; private set; } = [];
    public string? LastError { get; private set; }
    /// <summary>What the check box shows now (set by the Settings section).</summary>
    public bool? CheckboxOn { get; set; }

    public FolderHandlerSetting(IRegistryStore registry, string exe, bool fileStandIn)
    {
        Registry = registry;
        this.exe = exe;
        UsesFileStandIn = fileStandIn;
    }

    public static FolderHandlerSetting For(AppServices services) => shared ??= Create(services.Environment);

    /// <summary>Under <c>SE_E2E=1</c> always the file stand-in, never the registry; only a normal run gets the real one.</summary>
    public static IRegistryStore CreateRegistry(AppEnvironment environment) =>
        environment.RegistryFile is { } file ? new FileRegistryStore(file)
        : environment.IsE2E ? throw new InvalidOperationException("A test run has no stand-in for the registry.")
        : new HkcuRegistry();

    public static FolderHandlerSetting Create(AppEnvironment environment) =>
        new(CreateRegistry(environment), Environment.ProcessPath ?? "SuperExplorer.exe", environment.RegistryFile != null);

    /// <summary>The state as the registry has it now.</summary>
    public FolderHandlerState Read()
    {
        Reads++;
        return FolderHandlerRules.Read(Registry);
    }

    public Task<FolderHandlerState> ReadAsync() => Task.Run(Read);

    /// <summary>
    /// Switches it on or off and answers the state afterwards, read afresh. A failure is a sentence (<paramref name="error"/>), not a throw.
    /// </summary>
    public async Task<(FolderHandlerState State, IReadOnlyList<string> Skipped, string? Error)> SetAsync(bool on) =>
        await Task.Run(() =>
        {
            IReadOnlyList<string> skipped = [];
            string? error = null;
            try
            {
                Writes++;
                if (on) skipped = FolderHandlerRules.Enable(Registry, exe).Skipped;
                else FolderHandlerRules.Disable(Registry);
            }
            catch (Exception e) when (e is UnauthorizedAccessException or SecurityException or IOException or InvalidOperationException)
            {
                error = $"Windows would not let Super Explorer change this: {e.Message}";
            }
            LastSkipped = skipped;
            LastError = error;
            return (Read(), skipped, error);
        });

    /// <summary>The words under the check box for a state: who else holds a place, what was left alone, or what went wrong.</summary>
    public static string Note(FolderHandlerState state, IReadOnlyList<string> skipped, string? error)
    {
        if (error != null) return error;
        var lines = new List<string>(skipped);
        if (lines.Count == 0 && state.OtherName is { } other && !state.IsOn) lines.Add($"Now: {other} opens folders.");
        else if (lines.Count == 0 && state.OtherName is { } also) lines.Add($"{also} still holds a place this switch does not take.");
        return string.Join(" ", lines);
    }
}
