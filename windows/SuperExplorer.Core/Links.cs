namespace SuperExplorer.Core;

public enum LinkKind { None, Shortcut, SymbolicLink, Junction }

public static class LinkKinds
{
    // reparse tags (winnt.h)
    private const uint MountPoint = 0xA0000003, SymLink = 0xA000000C;

    /// <summary>
    /// What kind of pointer a directory entry is. Only symbolic links and junctions among the reparse points: cloud placeholders,
    /// deduplicated files and app aliases are reparse points too, and are the file itself to the user.
    /// </summary>
    public static LinkKind Of(string name, bool isDirectory, FileAttributes attributes, uint reparseTag)
    {
        if (attributes.HasFlag(FileAttributes.ReparsePoint))
        {
            if (reparseTag == SymLink) return LinkKind.SymbolicLink;
            if (reparseTag == MountPoint) return LinkKind.Junction;
        }
        return !isDirectory && Kinds.ExtensionOf(name) == "lnk" ? LinkKind.Shortcut : LinkKind.None;
    }
}

/// <summary>What a link leads to.</summary>
public enum LinkTargetKind
{
    /// <summary>A folder, at <see cref="LinkTarget.Path"/>: it is entered.</summary>
    Folder,
    /// <summary>The original is gone.</summary>
    Broken,
    /// <summary>A file, or nothing on a disk (a Control Panel page): Windows opens the link itself, with its arguments.</summary>
    Shell,
}

public readonly record struct LinkTarget(LinkTargetKind Kind, string? Path = null);

/// <summary>A selection with its links looked through, ready for <see cref="OpenPlan"/>.</summary>
/// <param name="Entries">A link to a folder stands here as that folder; a broken link is left out.</param>
/// <param name="Broken">The names of the broken links.</param>
public sealed record LinkPlan(IReadOnlyList<FileEntry> Entries, IReadOnlyList<string> Broken)
{
    public static LinkPlan For(IReadOnlyList<FileEntry> selection, Func<FileEntry, LinkTarget> resolve)
    {
        var entries = new List<FileEntry>();
        var broken = new List<string>();
        foreach (var entry in selection)
        {
            var target = entry.IsLink ? resolve(entry) : new LinkTarget(LinkTargetKind.Shell);
            if (target.Kind == LinkTargetKind.Broken) broken.Add(entry.Name);
            else if (target.Kind == LinkTargetKind.Folder) entries.Add(entry with { Path = target.Path!, IsDirectory = true });
            else entries.Add(entry);
        }
        return new LinkPlan(entries, broken);
    }
}
