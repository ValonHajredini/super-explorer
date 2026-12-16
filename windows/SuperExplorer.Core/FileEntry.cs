namespace SuperExplorer.Core;

/// <summary>
/// One directory entry as a listing reports it. A plain value: views, sorting and the status text work on these, never on a path
/// plus a second look at the disk.
/// </summary>
public sealed record FileEntry
{
    /// <summary>The absolute path: always <c>&lt;the folder as the pane names it&gt;\&lt;name&gt;</c>.</summary>
    public required string Path { get; init; }
    public required string Name { get; init; }
    /// <summary>A folder you can enter.</summary>
    public bool IsDirectory { get; init; }
    /// <summary>The file has the Hidden attribute. Hidden on Windows is an attribute, never a leading dot.</summary>
    public bool IsHidden { get; init; }
    /// <summary>The file has the System attribute (what Explorer calls a protected operating system file when it is hidden too).</summary>
    public bool IsSystem { get; init; }
    /// <summary>Is this entry a pointer to another one: a shortcut, a symbolic link, a junction (a cloud placeholder is not).</summary>
    public LinkKind Link { get; init; }
    /// <summary>Drawn with the arrow, and opened as what it points at.</summary>
    public bool IsLink => Link != LinkKind.None;
    /// <summary>Bytes for a file; null for a folder (the Size column stays empty, as in Explorer).</summary>
    public long? Size { get; init; }
    /// <summary>UTC.</summary>
    public DateTime? Modified { get; init; }
    /// <summary>UTC.</summary>
    public DateTime? Created { get; init; }

    private readonly string? kind;
    /// <summary>What the Type column says ("File folder", "Text Document"…). The shell's own words when the lister asked for them.</summary>
    public string Kind
    {
        get => kind ?? Kinds.Fallback(Name, IsDirectory);
        init => kind = value;
    }

    /// <summary>Lower-case extension without the dot; "" for a folder and for a name without one.</summary>
    public string Extension => IsDirectory ? "" : Kinds.ExtensionOf(Name);

    /// <summary>A folder whose size is measured (w_27): not a link to one — the link weighs nothing like its target, and measuring through it would count the target twice.</summary>
    public bool HasMeasurableSize => IsDirectory && !IsLink;

    /// <summary>Left out of a list until the user asks for hidden items (Ctrl+H): hidden files and system files.</summary>
    public bool IsHiddenFromList => IsHidden || IsSystem;
}

/// <summary>The Type column when the shell was not asked: Explorer's wording for a type nobody registered.</summary>
public static class Kinds
{
    /// <summary>"pdf" for "Report.PDF"; "" for "README" and for a name that ends in a dot. A leading dot alone is no extension (".gitignore").</summary>
    public static string ExtensionOf(string name)
    {
        var dot = name.LastIndexOf('.');
        if (dot <= 0 || dot == name.Length - 1) return "";
        return name[(dot + 1)..].ToLowerInvariant();
    }

    /// <summary>"File folder" · "PDF File" · "File" — what Explorer says for an extension with no registered name.</summary>
    public static string Fallback(string name, bool isDirectory)
    {
        if (isDirectory) return "File folder";
        var ext = ExtensionOf(name);
        return ext.Length == 0 ? "File" : ext.ToUpperInvariant() + " File";
    }
}
