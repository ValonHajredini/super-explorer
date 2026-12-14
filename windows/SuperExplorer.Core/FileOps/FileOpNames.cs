using System.Text.RegularExpressions;

namespace SuperExplorer.Core;

/// <summary>The kinds of empty file the app creates.</summary>
public enum NewFileKind { Text, Markdown }

/// <summary>
/// The names operations give ("New folder (2)", "a - Copy.txt", as Explorer words them) and the rules of a rename that are not
/// about which characters Windows takes (those are <see cref="FileNaming"/>'s).
/// </summary>
public static partial class FileOpNames
{
    /// <summary>"site.tar.gz" → ("site", ".tar.gz"); a folder has no extension; neither has ".gitignore".</summary>
    public static (string Base, string Extension) Split(string name, bool isDirectory)
    {
        if (isDirectory) return (name, "");
        var dot = name.LastIndexOf('.');
        if (dot <= 0 || dot == name.Length - 1) return (name, "");
        var stem = name[..dot];
        if (stem.EndsWith(".tar", StringComparison.OrdinalIgnoreCase) && stem.Length > 4) dot -= 4;
        return (name[..dot], name[dot..]);
    }

    private static string Numbered(string stem, string extension, int n) => n <= 1 ? stem + extension : $"{stem} ({n}){extension}";

    public static string NewFolder(int n) => Numbered("New folder", "", n);

    public static string NewFile(NewFileKind kind, int n) =>
        kind == NewFileKind.Text ? Numbered("New Text Document", ".txt", n) : Numbered("New Markdown Document", ".md", n);

    /// <summary>The n-th name of a copy made beside its original. Copying a copy keeps counting instead of piling up "- Copy - Copy".</summary>
    public static string Copy(string name, bool isDirectory, int n)
    {
        var (stem, extension) = Split(name, isDirectory);
        var bare = CopyTail().Replace(stem, "");
        return Numbered((bare.Length == 0 ? stem : bare) + " - Copy", extension, n);
    }

    [GeneratedRegex(@" - Copy( \([0-9]+\))?$")]
    private static partial Regex CopyTail();

    /// <summary>How much of a name a rename selects: the name without its extension; all of a folder's.</summary>
    public static int BaseNameLength(string name, bool isDirectory) => Split(name, isDirectory).Base.Length;

    /// <summary>Does this rename change or drop a file's extension (so the user is asked first)? Gaining one is not a question.</summary>
    public static bool ChangesExtension(string oldName, string newName, bool isDirectory)
    {
        if (isDirectory) return false;
        var before = Kinds.ExtensionOf(oldName);
        return before.Length > 0 && before != Kinds.ExtensionOf(newName);
    }
}
