namespace SuperExplorer.Core;

/// <summary>
/// "Files tagged X" (w_40): a pane's second overlay besides a search. The pane keeps the tag's name; the files are the app's (looked up in the
/// tag index and checked against each file's own tags) and take the place of the folder's entries (<see cref="PaneEntries.SetOverrideAsync"/>).
/// At most one overlay is open: starting a search closes a tag's list and the other way round. Back, Up and any navigation close it first;
/// the selected files that sit in the pane's folder stay selected, else the selection from before comes back (as for a search).
/// </summary>
public sealed partial class PaneState
{
    /// <summary>The tag whose files the pane lists instead of its folder; null = it shows its folder.</summary>
    public string? TaggedFiles { get; private set; }

    /// <summary>A search or a tag's list is open: Back closes it before it touches the history.</summary>
    public bool HasOverlay => Search != null || TaggedFiles != null;

    /// <summary>Opens the list of the files wearing <paramref name="name"/> (null or blank closes it). False when nothing changed.</summary>
    public bool SetTaggedFiles(string? name)
    {
        var clean = TagNames.Clean(name);
        if (clean == null) return CloseTaggedFiles();
        if (TaggedFiles != null && TagNames.Same(TaggedFiles, clean)) return false;
        if (!HasOverlay)
        {
            selectionBeforeSearch = Selection;
            anchorBeforeSearch = Anchor;
        }
        Search = null; // one overlay at a time: the tag's list takes a search's place
        TaggedFiles = clean;
        return true;
    }

    /// <summary>Closes the tag's list: files that are directly in the folder stay selected, else the old selection comes back. False when none was open.</summary>
    public bool CloseTaggedFiles()
    {
        if (TaggedFiles == null) return false;
        TaggedFiles = null;
        var kept = FolderSelection();
        if (kept.Count > 0)
        {
            Selection = kept;
            Anchor = Anchor != null && kept.Contains(Anchor, PathUtil.Comparer) ? Anchor : kept[^1];
        }
        else
        {
            Selection = selectionBeforeSearch;
            Anchor = anchorBeforeSearch;
        }
        selectionBeforeSearch = [];
        anchorBeforeSearch = null;
        return true;
    }
}

/// <summary>A file the tag index says wears a tag, as the list shows it.</summary>
public static class TagEntries
{
    /// <summary>The entry for a path, or null when it is not there. Reads the file system: call off the UI thread.</summary>
    public static FileEntry? Make(string path, Func<string, bool, string> kindOf)
    {
        try
        {
            var normalized = PathUtil.Normalize(path);
            FileSystemInfo info = Directory.Exists(PathUtil.Extended(normalized)) ? new DirectoryInfo(PathUtil.Extended(normalized)) : new FileInfo(PathUtil.Extended(normalized));
            if (!info.Exists) return null;
            var isDirectory = info is DirectoryInfo;
            var name = PathUtil.Name(normalized);
            var link = info.Attributes.HasFlag(FileAttributes.ReparsePoint) && isDirectory ? LinkKind.Junction
                : !isDirectory && Kinds.ExtensionOf(name) == "lnk" ? LinkKind.Shortcut : LinkKind.None;
            return new FileEntry
            {
                Path = normalized, Name = name, IsDirectory = isDirectory,
                IsHidden = info.Attributes.HasFlag(FileAttributes.Hidden), IsSystem = info.Attributes.HasFlag(FileAttributes.System),
                Link = link,
                Size = isDirectory ? null : ((FileInfo)info).Length,
                Modified = info.LastWriteTimeUtc.Year > 1700 ? info.LastWriteTimeUtc : null,
                Created = info.CreationTimeUtc.Year > 1700 ? info.CreationTimeUtc : null,
                Kind = kindOf(name, isDirectory),
            };
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { return null; }
    }
}
