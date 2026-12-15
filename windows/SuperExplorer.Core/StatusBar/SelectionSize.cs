namespace SuperExplorer.Core;

/// <summary>What the selection adds up to (the status bar's "1 selected (184 KB)").</summary>
public sealed record SelectionSummary
{
    public int Files { get; init; }
    /// <summary>Selected folders: their size needs a walk (w_27).</summary>
    public int Folders { get; init; }
    public long FileBytes { get; init; }
    /// <summary>Bytes of the selected folders somebody has measured.</summary>
    public long FolderBytes { get; init; }
    /// <summary>Folders nobody has measured: their size is not in <see cref="TotalBytes"/>.</summary>
    public int UnmeasuredFolders { get; init; }
    /// <summary>Selected paths the listing does not hold (yet): counted in "N selected", not in any size.</summary>
    public int Unlisted { get; init; }

    public long TotalBytes => FileBytes + FolderBytes;
    /// <summary>Something with a size is selected (files, or a folder that has been measured).</summary>
    public bool HasKnownSize => Files > 0 || Folders > UnmeasuredFolders;
    /// <summary>Every selected folder is in the total.</summary>
    public bool IsComplete => UnmeasuredFolders == 0;
}

public static class SelectionSize
{
    /// <summary>
    /// Adds up the selected entries: <paramref name="selection"/> is what the pane has selected, <paramref name="entries"/> what it
    /// lists. Pure and thread-safe — the app runs it off the UI thread for a big folder, and <paramref name="isCancelled"/> (asked
    /// every few thousand entries) lets a newer selection stop an older one. Null when cancelled.
    /// </summary>
    public static SelectionSummary? Summarize(
        IReadOnlyList<string> selection, IReadOnlyList<FileEntry> entries, Func<string, long?>? folderSize = null,
        Func<bool>? isCancelled = null)
    {
        if (selection.Count == 0) return new SelectionSummary();
        var wanted = new HashSet<string>(selection, PathUtil.Comparer);
        int files = 0, folders = 0, unmeasured = 0, found = 0;
        long fileBytes = 0, folderBytes = 0;
        for (var i = 0; i < entries.Count && found < wanted.Count; i++)
        {
            if ((i & 0x7FF) == 0 && isCancelled?.Invoke() == true) return null;
            var entry = entries[i];
            if (!wanted.Contains(entry.Path)) continue;
            found++;
            if (entry.IsDirectory)
            {
                folders++;
                if (folderSize?.Invoke(entry.Path) is { } size) folderBytes += Math.Max(0, size);
                else unmeasured++;
            }
            else
            {
                files++;
                fileBytes += Math.Max(0, entry.Size ?? 0);
            }
        }
        return new SelectionSummary
        {
            Files = files, Folders = folders, FileBytes = fileBytes, FolderBytes = folderBytes,
            UnmeasuredFolders = unmeasured, Unlisted = Math.Max(0, wanted.Count - found),
        };
    }
}
