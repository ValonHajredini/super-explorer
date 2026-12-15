namespace SuperExplorer.Core;

/// <summary>
/// "Retry as administrator": the app starts a second copy of itself, elevated, that shows just the folder. It is its own app (its own
/// user data inside <c>elevated\</c>, so it never writes over the real session and settings) and never hands the folder to the
/// running, non-elevated one.
/// </summary>
public static class ElevatedLaunch
{
    public const string Argument = "--elevated-view";

    /// <summary>The arguments of the elevated copy for <paramref name="folder"/>.</summary>
    public static string Arguments(string folder) => $"{Argument} \"{PathUtil.Normalize(folder)}\"";

    /// <summary>The folder when <paramref name="args"/> is an elevated launch.</summary>
    public static string? TryParse(IReadOnlyList<string> args) =>
        args.Count >= 2 && args[0] == Argument && args[1].Length > 0 ? PathUtil.Normalize(args[1]) : null;

    /// <summary>The environment of the elevated copy: its own user data, opening on the folder.</summary>
    public static AppEnvironment For(AppEnvironment environment, string folder) =>
        environment with { UserData = PathUtil.Combine(environment.UserData, "elevated"), StartPath = folder };
}
