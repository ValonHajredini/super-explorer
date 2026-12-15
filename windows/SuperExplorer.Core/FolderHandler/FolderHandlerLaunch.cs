namespace SuperExplorer.Core;

public enum LaunchKind
{
    /// <summary>Not started as a folder handler: an ordinary launch.</summary>
    Ordinary,
    /// <summary>Open <see cref="LaunchDecision.Arguments"/> here, as any hand-over does.</summary>
    Open,
    /// <summary>Win+E: no folder was named; open the home folder.</summary>
    OpenHome,
    /// <summary>Give the place to Explorer: <see cref="LaunchDecision.Target"/> is its argument (null: no argument).</summary>
    Explorer,
}

public sealed record LaunchDecision(LaunchKind Kind, IReadOnlyList<string> Arguments, string? Target = null, string? Why = null);

/// <summary>
/// What a launch that came through our registry entries does. The command line our verb passes carries <see cref="FolderHandlerRules.Marker"/>;
/// the Alt key is read when the process starts. Alt held, or a place with no real path (Control Panel, the Recycle Bin, This PC,
/// <c>shell:</c> addresses, anything that is no folder of a disk), goes back to Explorer.
/// </summary>
public static class FolderHandlerLaunch
{
    public static LaunchDecision Decide(IReadOnlyList<string> args, bool altHeld)
    {
        if (!args.Any(a => string.Equals(a, FolderHandlerRules.Marker, StringComparison.OrdinalIgnoreCase)))
            return new LaunchDecision(LaunchKind.Ordinary, args);
        var rest = args.Where(a => !string.Equals(a, FolderHandlerRules.Marker, StringComparison.OrdinalIgnoreCase)).ToList();
        var target = rest.Select(a => (a ?? "").Trim()).FirstOrDefault(a => a.Length > 0 && !a.StartsWith("--", StringComparison.Ordinal));
        if (altHeld) return new LaunchDecision(LaunchKind.Explorer, [], target, "Alt was held");
        if (target == null) return new LaunchDecision(LaunchKind.OpenHome, []);
        return HasRealPath(target)
            ? new LaunchDecision(LaunchKind.Open, [target])
            : new LaunchDecision(LaunchKind.Explorer, [], target, "no folder on a disk");
    }

    /// <summary>A folder or drive of a disk: a full path or a <c>file:</c> address. Not <c>shell:</c>, <c>::{…}</c>, other addresses, or the Recycle Bin.</summary>
    public static bool HasRealPath(string target)
    {
        var text = target.Trim().Trim('"');
        if (text.Length == 0) return false;
        if (text.StartsWith("file:", StringComparison.OrdinalIgnoreCase)) return Uri.TryCreate(text, UriKind.Absolute, out var uri) && uri.IsFile;
        if (text.StartsWith("::", StringComparison.Ordinal) || text.Contains("://", StringComparison.Ordinal)) return false;
        if (text.Contains('%') && text.Contains("%1", StringComparison.Ordinal)) return false; // an unexpanded placeholder
        if (text.StartsWith(@"\\?\GLOBALROOT", StringComparison.OrdinalIgnoreCase) || text.StartsWith(@"\\.\", StringComparison.Ordinal)) return false;
        // "shell:Downloads", "ms-settings:", "control:" : a scheme of two or more letters before the colon
        var colon = text.IndexOf(':');
        if (colon >= 2) return false;
        try
        {
            if (!Path.IsPathFullyQualified(text)) return false;
        }
        catch (ArgumentException) { return false; }
        return !text.Split('\\', '/').Any(part => part.Equals("$Recycle.Bin", StringComparison.OrdinalIgnoreCase));
    }
}
