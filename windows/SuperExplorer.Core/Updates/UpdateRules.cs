using System.Text.Json;

namespace SuperExplorer.Core;

// The pure rules of "is there a newer release" (the Mac's X19, for Windows): comparing versions, reading GitHub's release answer, picking
// the Windows installer out of a release's files. No network and no window here; the updater in Features/Updates asks and shows.

/// <summary>A dotted version: "0.9.15", "v0.9.15", "0.10"; a missing part is 0 and a pre-release suffix ("-beta") sorts below the plain version.</summary>
public readonly record struct AppVersion(int Major, int Minor, int Patch, string Suffix) : IComparable<AppVersion>
{
    public static AppVersion? Parse(string? text)
    {
        var t = (text ?? "").Trim().TrimStart('v', 'V');
        var plus = t.IndexOf('+');
        if (plus >= 0) t = t[..plus];
        var dash = t.IndexOf('-');
        var suffix = dash >= 0 ? t[(dash + 1)..] : "";
        var core = dash >= 0 ? t[..dash] : t;
        var parts = core.Split('.');
        if (parts.Length is 0 or > 4) return null;
        var numbers = new int[3];
        for (var i = 0; i < parts.Length; i++)
        {
            if (!int.TryParse(parts[i], System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out var n)) return null;
            if (i < 3) numbers[i] = n;
        }
        return new AppVersion(numbers[0], numbers[1], numbers[2], suffix);
    }

    public int CompareTo(AppVersion other)
    {
        var c = Major.CompareTo(other.Major);
        if (c != 0) return c;
        c = Minor.CompareTo(other.Minor);
        if (c != 0) return c;
        c = Patch.CompareTo(other.Patch);
        if (c != 0) return c;
        if (Suffix.Length == 0 && other.Suffix.Length == 0) return 0;
        if (Suffix.Length == 0) return 1;
        if (other.Suffix.Length == 0) return -1;
        return string.CompareOrdinal(Suffix, other.Suffix);
    }

    public override string ToString() => Suffix.Length == 0 ? $"{Major}.{Minor}.{Patch}" : $"{Major}.{Minor}.{Patch}-{Suffix}";
}

/// <summary>A release that has the Windows installer.</summary>
public sealed record ReleaseInfo(string Tag, string Version, string PageUrl, string AssetName, string AssetUrl, long Size, string? Sha256);

public static class UpdateFeed
{
    /// <summary>The Windows installer's file name ends like this ("SuperExplorer-0.9.15-setup.exe").</summary>
    public const string InstallerSuffix = "-setup.exe";

    /// <summary>
    /// The release GitHub's "latest release" answer describes, or null: a draft or pre-release, a release without the installer, a tag that
    /// is no version, JSON that is not a release. The download must be on https.
    /// </summary>
    public static ReleaseInfo? Parse(string json, bool allowLocalHttp = false)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return null;
            if (Bool(root, "draft") || Bool(root, "prerelease")) return null;
            var tag = Str(root, "tag_name");
            if (tag == null || AppVersion.Parse(tag) is not { } version) return null;
            if (!root.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array) return null;
            foreach (var asset in assets.EnumerateArray())
            {
                var name = Str(asset, "name");
                var url = Str(asset, "browser_download_url");
                if (name == null || url == null || !name.EndsWith(InstallerSuffix, StringComparison.OrdinalIgnoreCase)) continue;
                if (!IsAllowedAddress(url, allowLocalHttp)) continue;
                var digest = Str(asset, "digest");
                var sha = digest != null && digest.StartsWith("sha256:", StringComparison.OrdinalIgnoreCase) ? digest[7..].ToLowerInvariant() : null;
                var size = asset.TryGetProperty("size", out var s) && s.ValueKind == JsonValueKind.Number ? s.GetInt64() : 0;
                return new ReleaseInfo(tag, version.ToString(), Str(root, "html_url") ?? "", name, url, size, sha);
            }
            return null;
        }
        catch (JsonException) { return null; }
        catch (InvalidOperationException) { return null; }
    }

    /// <summary>https only; plain http only for this machine and only when a test asks.</summary>
    public static bool IsAllowedAddress(string url, bool allowLocalHttp)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri)) return false;
        if (uri.Scheme == Uri.UriSchemeHttps) return true;
        return allowLocalHttp && uri.Scheme == Uri.UriSchemeHttp && (uri.IsLoopback);
    }

    private static string? Str(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;

    private static bool Bool(JsonElement e, string name) => e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.True;
}

/// <summary>What the check found.</summary>
public enum UpdateOutcome { UpToDate, Available, Unreadable }

public static class UpdateDecision
{
    /// <summary>Is <paramref name="release"/> newer than the running <paramref name="current"/> version?</summary>
    public static UpdateOutcome Decide(string current, ReleaseInfo? release)
    {
        if (release == null || AppVersion.Parse(release.Version) is not { } latest || AppVersion.Parse(current) is not { } running) return UpdateOutcome.Unreadable;
        return latest.CompareTo(running) > 0 ? UpdateOutcome.Available : UpdateOutcome.UpToDate;
    }

    /// <summary>True when the file's SHA-256 (hex) is the one the release lists; no digest listed = nothing to compare, which is accepted.</summary>
    public static bool DigestMatches(string? listed, string actualHex) =>
        listed == null || string.Equals(listed, actualHex, StringComparison.OrdinalIgnoreCase);

    /// <summary>The words of the button: "Update" while idle, the percent while downloading.</summary>
    public static string ButtonText(string version, int? percent) =>
        percent is { } p ? $"Updating… {p}%" : $"Update to {version}";
}
