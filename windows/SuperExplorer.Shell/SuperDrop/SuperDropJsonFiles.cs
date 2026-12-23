using System.Text.RegularExpressions;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// The file implementation of Core's <see cref="ISuperDropJsonFiles"/>: <c>name</c> → <c>&lt;user data&gt;\settings\name.json</c>, or <c>superdrop/name</c> →
/// <c>&lt;user data&gt;\superdrop\name.json</c>. Nothing else is reachable: a name is lower-case letters, digits, '.', '-' and '_', so it can never name another place.
/// A write goes to a temporary file and replaces the old one in one step (a crash leaves the old document, never half a new one).
/// </summary>
public sealed partial class SuperDropJsonFiles(string userDataFolder) : ISuperDropJsonFiles
{
    [GeneratedRegex(@"^(superdrop/)?[a-z0-9][a-z0-9._-]{0,63}$")]
    private static partial Regex NamePattern();

    public string? Path(string name)
    {
        if (!NamePattern().IsMatch(name) || name.Contains("..", StringComparison.Ordinal)) return null;
        return name.StartsWith("superdrop/", StringComparison.Ordinal)
            ? System.IO.Path.Combine(userDataFolder, "superdrop", name["superdrop/".Length..] + ".json")
            : System.IO.Path.Combine(userDataFolder, "settings", name + ".json");
    }

    public string? Read(string name)
    {
        var path = Path(name);
        if (path is null || !File.Exists(path)) return null;
        try { return SuperDropFileIo.ReadAllText(path); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    public void Write(string name, string json)
    {
        var path = Path(name) ?? throw new ArgumentException("That is not a name of a Super Drop document.", nameof(name));
        var folder = System.IO.Path.GetDirectoryName(path)!;
        Directory.CreateDirectory(folder);
        var temporary = System.IO.Path.Combine(folder, "." + System.IO.Path.GetFileNameWithoutExtension(path) + "-" + Guid.NewGuid().ToString("N")[..8] + ".tmp");
        File.WriteAllText(temporary, json);
        SuperDropFileIo.Replace(temporary, path);
    }
}
