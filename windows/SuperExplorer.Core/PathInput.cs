using System.Globalization;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// What the address bar does with typed or pasted text: clean it, say where it leads, suggest folders while it is typed. It asks
/// the disk, so callers run <see cref="Resolve"/> and <see cref="Suggestions"/> off the UI thread.
/// </summary>
public static class PathInput
{
    /// <summary>At most this many folders are suggested.</summary>
    public const int MaxSuggestions = 12;

    /// <summary>Where typed text leads.</summary>
    public abstract record Resolution;
    /// <summary>Open this folder.</summary>
    public sealed record FolderTarget(string Path) : Resolution;
    /// <summary>A file: open its folder and select it.</summary>
    public sealed record FileTarget(string Folder, string Select) : Resolution;
    /// <summary>Nothing to open; the message is plain words.</summary>
    public sealed record Failure(string Message) : Resolution;

    private static readonly (char Open, char Close)[] QuotePairs = [('"', '"'), ('\'', '\''), ('“', '”'), ('‘', '’'), ('`', '`')];

    /// <summary>Trim, drop one pair of surrounding quotes ("Copy as path" adds them), trim again.</summary>
    public static string StripQuotes(string input)
    {
        var s = (input ?? "").Trim();
        foreach (var (open, close) in QuotePairs)
            if (s.Length >= 2 && s[0] == open && s[^1] == close) return s[1..^1].Trim();
        return s;
    }

    /// <summary>
    /// Typed text → a path (absolute or relative, maybe with a trailing backslash): quotes off, a <c>file:</c> URL decoded,
    /// <c>%NAME%</c> variables and a leading <c>~</c> expanded, slashes turned. Null = a file URL that names no path.
    /// </summary>
    public static string? Clean(string raw, string home, Func<string, string?>? variable = null)
    {
        var s = StripQuotes(raw);
        if (s.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
        {
            if (!Uri.TryCreate(s, UriKind.Absolute, out var url) || !url.IsFile) return null;
            var local = url.LocalPath;
            if (local.StartsWith(@"\\localhost\", StringComparison.OrdinalIgnoreCase)) local = local[12..];
            return local.Length == 0 ? null : local;
        }
        s = Expand(s, variable ?? Environment.GetEnvironmentVariable).Replace('/', '\\');
        if (s == "~") return home;
        return s.StartsWith(@"~\", StringComparison.Ordinal) ? PathUtil.Normalize(home).TrimEnd('\\') + s[1..] : s;
    }

    /// <summary><c>%USERPROFILE%\x</c> → its value; a name nobody defines stays as typed (it may be a folder's name).</summary>
    private static string Expand(string text, Func<string, string?> variable)
    {
        var result = new StringBuilder();
        var at = 0;
        while (at < text.Length)
        {
            var open = text.IndexOf('%', at);
            var close = open < 0 ? -1 : text.IndexOf('%', open + 1);
            if (close < 0) break;
            var value = close > open + 1 ? variable(text[(open + 1)..close]) : null;
            if (value == null)
            {
                result.Append(text, at, close - at); // the second % may open the next name
                at = close;
                continue;
            }
            result.Append(text, at, open - at).Append(value);
            at = close + 1;
        }
        return result.Append(text, at, text.Length - at).ToString();
    }

    /// <summary>The absolute path <paramref name="cleaned"/> names, seen from <paramref name="cwd"/>.</summary>
    private static string Absolute(string cleaned, string cwd)
    {
        if (cleaned.StartsWith(@"\\", StringComparison.Ordinal)) return PathUtil.Normalize(cleaned);
        if (cleaned.Length >= 2 && char.IsAsciiLetter(cleaned[0]) && cleaned[1] == ':') return PathUtil.Normalize(cleaned);
        // "\x" is the root of the drive (or share) we are on
        if (cleaned.StartsWith('\\')) return PathUtil.Normalize(PathUtil.RootOf(cwd).TrimEnd('\\') + cleaned);
        return PathUtil.Normalize(PathUtil.Normalize(cwd).TrimEnd('\\') + "\\" + cleaned);
    }

    /// <summary>Where <paramref name="raw"/> leads. A junction or link keeps its own path (it is not resolved).</summary>
    public static Resolution Resolve(string raw, string cwd, string home, Func<string, string?>? variable = null)
    {
        var cleaned = Clean(raw, home, variable);
        if (cleaned == null) return new Failure("That isn’t a valid file URL.");
        if (cleaned.Length == 0) return new Failure("Type a path to go to.");
        var target = Absolute(cleaned, cwd);
        var missing = new Failure($"“{target}” doesn’t exist.");
        if (target[PathUtil.RootOf(target).Length..].IndexOfAny(['*', '?', '<', '>', '|', '"', ':']) >= 0) return missing;
        FileAttributes attributes;
        try { attributes = File.GetAttributes(target); }
        catch (UnauthorizedAccessException) { return new Failure($"You don’t have permission to open “{target}”."); }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException or ArgumentException or NotSupportedException)
        {
            return missing;
        }
        catch (IOException) { return new Failure($"Windows can’t reach “{target}”."); }
        if (attributes.HasFlag(FileAttributes.Directory)) return new FolderTarget(AsSpelledOnDisk(target));
        var folder = AsSpelledOnDisk(PathUtil.Parent(target));
        return new FileTarget(folder, PathUtil.Combine(folder, SpelledName(folder, PathUtil.Name(target))));
    }

    /// <summary>
    /// The path with every name spelled as the disk has it (NTFS answers to any case, but a pane titled "users" whose Up selects
    /// a name the listing does not have would be wrong). Junctions and links are not resolved; a drive letter is capitalised; a
    /// server and share stay as typed.
    /// </summary>
    public static string AsSpelledOnDisk(string path)
    {
        var parts = PathUtil.Components(path);
        if (parts.Count == 0) return PathUtil.Normalize(path);
        var spelled = parts[0];
        foreach (var part in parts.Skip(1)) spelled = PathUtil.Combine(spelled, SpelledName(spelled, part));
        return spelled;
    }

    private static string SpelledName(string folder, string typed)
    {
        try
        {
            var options = new EnumerationOptions { MatchCasing = MatchCasing.CaseInsensitive, AttributesToSkip = 0 };
            var found = Directory.EnumerateFileSystemEntries(folder, typed, options).FirstOrDefault();
            var name = found == null ? null : Path.GetFileName(found);
            return name != null && PathUtil.Comparer.Equals(name, typed) ? name : typed;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return typed; }
    }

    /// <summary>What "the same name" means while typing: case, accents and Unicode form do not matter ("ube" finds "Übergröße").</summary>
    public static string Fold(string name)
    {
        var result = new StringBuilder();
        foreach (var c in name.Normalize(NormalizationForm.FormD).ToLowerInvariant())
        {
            if (CharUnicodeInfo.GetUnicodeCategory(c) is UnicodeCategory.NonSpacingMark or UnicodeCategory.SpacingCombiningMark
                or UnicodeCategory.EnclosingMark) continue;
            result.Append(c switch
            {
                'ß' => "ss", 'æ' => "ae", 'œ' => "oe", 'ø' => "o", 'ł' => "l", 'đ' or 'ð' => "d", 'ς' => "σ", _ => c.ToString(),
            });
        }
        return result.ToString().Normalize(NormalizationForm.FormC);
    }

    /// <summary>
    /// Subfolders (full paths) whose name starts with the last segment of <paramref name="raw"/>. Files are never offered; hidden
    /// folders only with <paramref name="includeHidden"/> or when a leading dot was typed for a dot-folder.
    /// </summary>
    public static IReadOnlyList<string> Suggestions(
        string raw, string cwd, string home, bool includeHidden = false, IComparer<string>? names = null,
        Func<string, string?>? variable = null, int limit = MaxSuggestions)
    {
        if (StripQuotes(raw) == "~") return [PathUtil.Normalize(home)];
        var input = Clean(raw, home, variable);
        if (string.IsNullOrEmpty(input)) return [];
        var slash = input.LastIndexOf('\\');
        // "D:" is the drive itself, not a name to complete
        if (slash < 0 && input.Contains(':')) return [];
        var parent = Absolute(slash < 0 ? "." : input[..(slash + 1)], cwd);
        var segment = input[(slash + 1)..];
        var prefix = Fold(segment);
        try
        {
            var options = new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = true };
            return new DirectoryInfo(parent).EnumerateDirectories("*", options)
                .Where(d => Fold(d.Name).StartsWith(prefix, StringComparison.Ordinal))
                .Where(d => includeHidden || (d.Attributes & (FileAttributes.Hidden | FileAttributes.System)) == 0
                    || (segment.StartsWith('.') && d.Name.StartsWith('.')))
                .Select(d => d.Name)
                .OrderBy(n => n, names ?? NaturalNameComparer.Instance)
                .Take(limit)
                .Select(n => PathUtil.Combine(parent, n))
                .ToList();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or System.Security.SecurityException)
        {
            return [];
        }
    }

    /// <summary>What Tab / → write into the field for a suggested folder: its path and a trailing backslash.</summary>
    public static string Completion(string folder) => folder.EndsWith('\\') ? folder : folder + "\\";
}
