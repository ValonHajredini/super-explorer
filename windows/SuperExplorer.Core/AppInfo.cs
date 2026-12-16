using System.Reflection;

namespace SuperExplorer.Core;

/// <summary>The app's name and version, as the About box, the window title and the tests read them.</summary>
public static class AppInfo
{
    public const string Name = "Super Explorer";

    /// <summary>
    /// "0.9.1" and the build number out of an informational version such as "0.9.1 (212)" — the form the build stamps
    /// (the repo's VERSION file, then the commit count). Anything else is taken as the version, with build 0.
    /// </summary>
    public static (string Version, int Build) ParseInformationalVersion(string? informational)
    {
        var text = (informational ?? "").Trim();
        if (text.Length == 0) return ("0.0.0", 0);
        var open = text.IndexOf('(');
        if (open > 0 && text.EndsWith(')') && int.TryParse(text.AsSpan(open + 1, text.Length - open - 2), out var build))
            return (text[..open].Trim(), build);
        return (text, 0);
    }

    /// <summary>The version stamped into the assembly that is asked about (the app's, when the app asks).</summary>
    public static (string Version, int Build) VersionOf(Assembly assembly) =>
        ParseInformationalVersion(assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion);

    /// <summary>"Version 0.9.1 (212)" — the About line, as on the Mac.</summary>
    public static string VersionLine(string version, int build) => $"Version {version} ({build})";
}
