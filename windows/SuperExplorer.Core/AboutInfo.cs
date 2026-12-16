using System.Reflection;

namespace SuperExplorer.Core;

/// <summary>
/// The words of the About window (Help ▸ About Super Explorer), built from the version the build stamped into the assembly — the
/// repo's <c>VERSION</c> file and the commit count — so the installer, the window and the tests all read the same numbers.
/// Pure: no window, no file.
/// </summary>
public sealed record AboutInfo(string Name, string Version, int Build, string VersionLine, string Tagline, string Licence, string LicenceUrl, string Copyright)
{
    /// <summary>The licence text in the repository: the code is MIT; the name and icon are not covered (TRADEMARKS.md).</summary>
    public const string LicenceFileUrl = "https://github.com/ValonHajredini/super-explorer/blob/main/LICENSE";

    public const string DefaultTagline = "A file explorer for Windows — Explorer’s power, with a calm look.";

    public static AboutInfo From(string? informationalVersion, string? copyright = null)
    {
        var (version, build) = AppInfo.ParseInformationalVersion(informationalVersion);
        return new AboutInfo(
            AppInfo.Name, version, build, AppInfo.VersionLine(version, build), DefaultTagline,
            "Open source under the MIT licence. The name and the icon are not covered by it.",
            LicenceFileUrl,
            string.IsNullOrWhiteSpace(copyright) ? "Copyright © 2026 Super Explorer" : copyright.Trim());
    }

    /// <summary>The About of the running app: the stamp of the assembly that asks.</summary>
    public static AboutInfo Of(Assembly assembly) =>
        From(assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion,
             assembly.GetCustomAttribute<AssemblyCopyrightAttribute>()?.Copyright);
}
