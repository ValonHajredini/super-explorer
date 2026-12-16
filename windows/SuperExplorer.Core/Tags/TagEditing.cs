namespace SuperExplorer.Core;

/// <summary>Pure edits of a file's tag list. Every tag the edit does not concern stays as it is, so tagging one thing never rewrites another.</summary>
public static class TagEdit
{
    /// <summary>The list with <paramref name="tag"/> added; nothing happens when a tag of that name is already there.</summary>
    public static IReadOnlyList<FileTag> Adding(FileTag tag, IReadOnlyList<FileTag> tags) =>
        Contains(tag.Name, tags) ? tags : [.. tags, tag];

    /// <summary>The list without the tags called <paramref name="name"/> (every spelling of it).</summary>
    public static IReadOnlyList<FileTag> Removing(string name, IReadOnlyList<FileTag> tags) =>
        tags.Where(t => !TagNames.Same(t.Name, name)).ToList();

    public static bool Contains(string name, IEnumerable<FileTag> tags) => tags.Any(t => TagNames.Same(t.Name, name));

    /// <summary>
    /// The list made to hold exactly the tags <paramref name="wanted"/> (names): the entries already there keep their place and colour, the
    /// ones not wanted go, the new ones are appended with the colour <paramref name="colorOf"/> says.
    /// </summary>
    public static IReadOnlyList<FileTag> Making(IReadOnlyList<FileTag> tags, IEnumerable<string> wanted, Func<string, TagColor> colorOf)
    {
        var names = wanted.ToList();
        var kept = tags.Where(t => names.Any(n => TagNames.Same(n, t.Name))).ToList();
        foreach (var name in names)
            if (!Contains(name, kept)) kept.Add(new FileTag(name, colorOf(name)));
        return kept;
    }

    /// <summary>Whether two lists are the same tags in the same order (names by <see cref="TagNames.Same"/>, colours exactly).</summary>
    public static bool Equal(IReadOnlyList<FileTag> a, IReadOnlyList<FileTag> b) =>
        a.Count == b.Count && a.Zip(b).All(p => p.First.Color == p.Second.Color && TagNames.Same(p.First.Name, p.Second.Name));
}

/// <summary>How many of the selected items wear a tag: what decides a menu line's check mark (all), its dash (some) or nothing.</summary>
public enum TagCoverage { None, Some, All }

public static class TagCoverages
{
    public static TagCoverage Of(string name, IReadOnlyList<IReadOnlyList<FileTag>> selection)
    {
        if (selection.Count == 0) return TagCoverage.None;
        var has = selection.Count(tags => TagEdit.Contains(name, tags));
        return has == 0 ? TagCoverage.None : has == selection.Count ? TagCoverage.All : TagCoverage.Some;
    }

    /// <summary>
    /// The same when the tags of some items are not known (null: a huge selection whose tags were not all read): never All then — the
    /// line that takes a tag off every item is offered only while every item is KNOWN to wear it.
    /// </summary>
    public static TagCoverage OfPartlyKnown(string name, IReadOnlyList<IReadOnlyList<FileTag>?> selection)
    {
        var known = selection.OfType<IReadOnlyList<FileTag>>().ToList();
        if (known.Count == selection.Count) return Of(name, known);
        return Of(name, known) == TagCoverage.None ? TagCoverage.None : TagCoverage.Some;
    }
}

public static class TagCoverageRules
{
    /// <summary>What choosing the line does: add the tag unless every item has it already, in which case take it off ("some" adds).</summary>
    public static bool Adds(this TagCoverage coverage) => coverage != TagCoverage.All;
}

/// <summary>What the Tags… editor offers while the user types.</summary>
public static class TagSuggestions
{
    /// <summary>The tags whose name contains what was typed, names that start with it first; everything when nothing was typed.</summary>
    public static IReadOnlyList<FileTag> Matching(string typed, IReadOnlyList<FileTag> list)
    {
        var needle = TagNames.Fold(TagNames.Clean(typed) ?? "");
        if (needle.Length == 0) return list;
        var starts = new List<FileTag>();
        var contains = new List<FileTag>();
        foreach (var tag in list)
        {
            var name = TagNames.Fold(tag.Name);
            if (name.StartsWith(needle, StringComparison.Ordinal)) starts.Add(tag);
            else if (name.Contains(needle, StringComparison.Ordinal)) contains.Add(tag);
        }
        return [.. starts, .. contains];
    }

    /// <summary>The tag Enter adds for what was typed: the listed tag of that name (it keeps its colour) or a new one with no colour.</summary>
    public static FileTag? TagToAdd(string typed, IReadOnlyList<FileTag> list)
    {
        if (TagNames.Clean(typed) is not { } name) return null;
        foreach (var tag in list)
            if (TagNames.Same(tag.Name, name)) return tag;
        return new FileTag(name);
    }
}

/// <summary>The rows of the sidebar's Tags section.</summary>
public static class TagSidebar
{
    /// <summary>At most this many tags by name are listed besides the colours.</summary>
    public const int MaxNamed = 12;

    /// <summary>The seven colours in order, then the named tags in use (most files first, then by name), no name twice.</summary>
    public static IReadOnlyList<FileTag> Rows(IEnumerable<(string Name, int Count)> inUse, Func<string, TagColor> colorOf)
    {
        var rows = new List<FileTag>(StandardTags.All);
        var named = 0;
        foreach (var (name, _) in inUse.Where(t => t.Name.Length > 0)
                     .OrderByDescending(t => t.Count).ThenBy(t => t.Name, StringComparer.CurrentCultureIgnoreCase))
        {
            if (named == MaxNamed) break;
            if (TagEdit.Contains(name, rows)) continue;
            rows.Add(new FileTag(name, colorOf(name)));
            named++;
        }
        return rows;
    }
}

/// <summary>What a tag edit asks for. Applied to every item with the same rule, so a read-modify-write never loses a tag the editor does not show.</summary>
public abstract record TagEditOp
{
    public sealed record Add(FileTag Tag) : TagEditOp;
    public sealed record Remove(string Name) : TagEditOp;
    /// <summary>Exactly these tags (names).</summary>
    public sealed record Set(IReadOnlyList<string> Names) : TagEditOp;
    public sealed record Clear : TagEditOp;

    /// <summary>Edit ▸ Undo's wording: "Add tag “Red”", "Remove tag “Red”", "Edit tags", "Remove all tags".</summary>
    public string Wording => this switch
    {
        Add a => $"Add tag “{a.Tag.Name}”",
        Remove r => $"Remove tag “{r.Name}”",
        Clear => "Remove all tags",
        _ => "Edit tags",
    };

    public IReadOnlyList<FileTag> Apply(IReadOnlyList<FileTag> tags, Func<string, TagColor> colorOf) => this switch
    {
        Add a => TagEdit.Adding(a.Tag.Color == TagColor.None ? a.Tag with { Color = colorOf(a.Tag.Name) } : a.Tag, tags),
        Remove r => TagEdit.Removing(r.Name, tags),
        Set s => TagEdit.Making(tags, s.Names, colorOf),
        _ => [],
    };
}

/// <summary>Why the tags of an item could not be written.</summary>
public enum TagFailureKind
{
    /// <summary>The file's drive keeps no alternate data streams (FAT, exFAT, most network shares): tags cannot live there.</summary>
    UnsupportedDrive,
    /// <summary>The file is read-only.</summary>
    ReadOnly,
    /// <summary>The file is gone.</summary>
    Missing,
    /// <summary>The stream holds something that is not ours: never rewritten.</summary>
    Unreadable,
    Other,
}

public sealed record TagFailure(string Path, TagFailureKind Kind, string? Volume = null, string? FileSystem = null);

/// <summary>The words of the sentence that says why tags cannot be written, and why a drive cannot hold them.</summary>
public static class TagWording
{
    /// <summary>"“Backup” (E:) uses the exFAT file system, which can’t keep tags."</summary>
    public static string DriveSentence(string? volume, string? fileSystem)
    {
        var drive = string.IsNullOrWhiteSpace(volume) ? "This drive" : $"“{volume}”";
        return string.IsNullOrWhiteSpace(fileSystem)
            ? $"{drive} can’t keep tags. Tags need a drive formatted as NTFS or ReFS."
            : $"{drive} uses the {fileSystem} file system, which can’t keep tags. Tags need a drive formatted as NTFS or ReFS.";
    }

    /// <summary>The dialog's title and detail for these failed items (at least one).</summary>
    public static (string Title, string Detail) Message(IReadOnlyList<TagFailure> failures)
    {
        var names = failures.Select(f => PathUtil.Name(f.Path)).ToList();
        var title = names.Count == 1 ? $"The tags of “{names[0]}” can’t be changed." : $"The tags of {names.Count} items can’t be changed.";
        var kinds = failures.Select(f => f.Kind).Distinct().ToList();
        string detail;
        if (kinds.Count == 1)
        {
            var first = failures[0];
            detail = first.Kind switch
            {
                TagFailureKind.UnsupportedDrive => DriveSentence(first.Volume, first.FileSystem),
                TagFailureKind.ReadOnly => names.Count == 1
                    ? $"“{names[0]}” is read-only. Clear Read-only in its Properties to change its tags."
                    : "They are read-only. Clear Read-only in their Properties to change their tags.",
                TagFailureKind.Missing => names.Count == 1 ? $"“{names[0]}” is no longer there." : "They are no longer there.",
                TagFailureKind.Unreadable => "The tags stored on the file are not ones this app wrote, so they were left alone.",
                _ => "You may not have permission to change them, or they are in use by another program.",
            };
        }
        else detail = string.Join(" ", failures.Select(f => f.Kind).Distinct().Select(k => k switch
        {
            TagFailureKind.UnsupportedDrive => "Some are on a drive that can’t keep tags (it is not NTFS or ReFS).",
            TagFailureKind.ReadOnly => "Some are read-only.",
            TagFailureKind.Missing => "Some are no longer there.",
            TagFailureKind.Unreadable => "Some hold tags this app did not write, so they were left alone.",
            _ => "Some could not be written to.",
        }));
        return (title, detail);
    }
}

/// <summary>"Files tagged “Urgent” · 2 items".</summary>
public static class TagListText
{
    public static string Banner(string name, int count) => $"Files tagged “{name}” · {(count == 1 ? "1 item" : count + " items")}";
    public static string Nothing(string name) => $"No files are tagged “{name}”.";
}
