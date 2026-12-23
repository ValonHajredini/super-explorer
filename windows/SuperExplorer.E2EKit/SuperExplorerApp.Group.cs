namespace SuperExplorer.E2EKit;

/// <summary>One app of a group launch (<see cref="SuperExplorerApp.LaunchManyAsync"/>): what <see cref="SuperExplorerApp.LaunchAsync(string, string?, string?, string, IReadOnlyDictionary{string, string}?, TimeSpan?, IReadOnlyList{string}?)"/> takes.</summary>
/// <param name="Env">Extra <c>SE_*</c> variables for this app only (its name on the network, its stand-in radio…).</param>
public sealed record AppLaunch(
    string StartPath, string? Home = null, string? UserData = null, string Appearance = "light",
    IReadOnlyDictionary<string, string>? Env = null, IReadOnlyList<string>? Args = null);

/// <summary>Apps started together for one test; disposing ends every one of them and gives back every slot.</summary>
public sealed class AppGroup(IReadOnlyList<SuperExplorerApp> apps) : IAsyncDisposable
{
    public IReadOnlyList<SuperExplorerApp> Apps { get; } = apps;
    public SuperExplorerApp this[int index] => Apps[index];
    public int Count => Apps.Count;

    public async ValueTask DisposeAsync()
    {
        foreach (var app in Apps) await app.QuitAsync();
    }
}
