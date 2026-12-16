using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core;

public enum ShellKind { PowerShell, Cmd, Wsl }

/// <summary>The terminal's saved choices (<c>settings\terminal.json</c>).</summary>
public sealed record TerminalSettings(ShellKind Shell = ShellKind.PowerShell, string? Distro = null, bool Follow = true)
{
    public string ToJson() => JsonSerializer.Serialize(new { shell = Shell.ToString(), distro = Distro, follow = Follow });

    /// <summary>A file that is missing, damaged or from another version: what is not understood takes its default.</summary>
    public static TerminalSettings FromJson(string? json)
    {
        var made = new TerminalSettings();
        if (string.IsNullOrWhiteSpace(json)) return made;
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return made;
            if (root.TryGetProperty("shell", out var shell) && shell.ValueKind == JsonValueKind.String
                && Enum.TryParse<ShellKind>(shell.GetString(), ignoreCase: true, out var kind) && Enum.IsDefined(kind))
                made = made with { Shell = kind };
            if (root.TryGetProperty("distro", out var distro) && distro.ValueKind == JsonValueKind.String)
                made = made with { Distro = distro.GetString() };
            if (root.TryGetProperty("follow", out var follow) && follow.ValueKind == JsonValueKind.False)
                made = made with { Follow = false };
        }
        catch (JsonException) { }
        return made;
    }
}

/// <summary>
/// How a path is written for each shell, so that no character of a name can do anything: dropped and pasted files type their
/// quoted paths (never Enter), and "follow folder" writes the <c>cd</c>.
/// </summary>
public static class TerminalText
{
    // PowerShell takes the typographic quotes for single quotes too
    private const string PowerShellQuotes = "'\u2018\u2019\u201A\u201B";

    public static string Quote(ShellKind kind, string path)
    {
        switch (kind)
        {
            case ShellKind.PowerShell:
                var quoted = new StringBuilder("'");
                foreach (var c in path)
                {
                    quoted.Append(c);
                    if (PowerShellQuotes.Contains(c)) quoted.Append(c);
                }
                return quoted.Append('\'').ToString();
            case ShellKind.Cmd:
                // %NAME% expands even inside quotes at cmd's prompt: each % goes outside them, escaped. Backslashes before a
                // closing quote are doubled, or a program would read \" as a quote of the name
                var parts = path.Split('%');
                var made = new StringBuilder("\"");
                for (var i = 0; i < parts.Length; i++)
                {
                    var trailing = parts[i].Length - parts[i].TrimEnd('\\').Length;
                    made.Append(parts[i]).Append('\\', trailing);
                    if (i < parts.Length - 1) made.Append("\"^%\"");
                }
                return made.Append('"').ToString();
            default:
                return "'" + ToWslPath(path).Replace("'", "'\\''") + "'";
        }
    }

    /// <summary>The text a drop or a paste of files types: every path quoted, a space after each, no Enter.</summary>
    public static string Paths(ShellKind kind, IEnumerable<string> paths)
    {
        var text = new StringBuilder();
        foreach (var path in paths)
            if (!path.Any(char.IsControl)) text.Append(Quote(kind, path)).Append(' ');
        return text.ToString();
    }

    /// <summary>A paste may not end the bracketed paste it is wrapped in and go on as keys.</summary>
    public static string PasteText(string text)
    {
        while (text.Contains("\u001b[201~", StringComparison.Ordinal)) text = text.Replace("\u001b[201~", "");
        return text;
    }

    /// <summary>The line that moves a shell to <paramref name="folder"/>, Enter included; null when it cannot go there.</summary>
    public static string? ChangeDirectory(ShellKind kind, string folder)
    {
        if (folder.Length == 0 || folder.Any(char.IsControl)) return null;
        return kind switch
        {
            ShellKind.PowerShell => $"Set-Location -LiteralPath {Quote(kind, folder)}\r",
            // cmd cannot be in a network folder
            ShellKind.Cmd => folder.StartsWith(@"\\", StringComparison.Ordinal) ? null : $"cd /d {Quote(kind, folder)}\r",
            _ => $" cd -- {Quote(kind, folder)}\r",
        };
    }

    /// <summary><c>C:\a b</c> becomes <c>/mnt/c/a b</c>; a WSL share its path inside; anything else stays as it is.</summary>
    public static string ToWslPath(string path)
    {
        if (path.Length >= 2 && path[1] == ':' && char.IsAsciiLetter(path[0]))
            return "/mnt/" + char.ToLowerInvariant(path[0]) + path[2..].Replace('\\', '/').TrimEnd('/');
        foreach (var share in new[] { @"\\wsl$\", @"\\wsl.localhost\" })
            if (path.StartsWith(share, StringComparison.OrdinalIgnoreCase))
            {
                var inside = path[share.Length..];
                var slash = inside.IndexOf('\\');
                return slash < 0 ? "/" : inside[slash..].Replace('\\', '/');
            }
        return path;
    }

    /// <summary>A folder inside WSL as Windows names it; null when the distribution is not known and it is not on a drive.</summary>
    public static string? FromWslPath(string path, string? distro)
    {
        if (!path.StartsWith('/')) return null;
        if (path.StartsWith("/mnt/", StringComparison.Ordinal) && path.Length >= 6 && char.IsAsciiLetter(path[5]) && (path.Length == 6 || path[6] == '/'))
            return char.ToUpperInvariant(path[5]) + @":\" + path[Math.Min(path.Length, 7)..].Replace('/', '\\');
        return string.IsNullOrEmpty(distro) ? null : @"\\wsl$\" + distro + path.TrimEnd('/').Replace('/', '\\');
    }
}
