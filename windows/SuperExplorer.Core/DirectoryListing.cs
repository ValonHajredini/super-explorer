namespace SuperExplorer.Core;

/// <summary>What listing one folder gave: its entries, or the reason it could not be read (a Win32 error code and the system's words).</summary>
public sealed record DirectoryListing(string Folder, IReadOnlyList<FileEntry> Entries, int ErrorCode = 0, string? SystemMessage = null)
{
    public bool Failed => ErrorCode != 0;
}

/// <summary>Lists one folder, off the UI thread. The Windows one is SuperExplorer.Shell's <c>DirectoryLister</c>; tests hand in a fake.</summary>
public interface IDirectoryLister
{
    /// <summary>Never throws for a folder that cannot be read: the answer says so (<see cref="DirectoryListing.Failed"/>).</summary>
    Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default);
}

/// <summary>The steps between a folder's raw listing and the rows a pane shows: hidden items out unless asked for, then Explorer's order.</summary>
public static class EntryPipeline
{
    public static List<FileEntry> Display(
        IEnumerable<FileEntry> raw, bool showHidden, SortSpec sort, IComparer<string>? names = null, bool foldersFirst = true, Func<string, long?>? folderSizes = null)
    {
        var shown = showHidden ? raw : raw.Where(e => !e.IsHiddenFromList);
        // w_27: with measured folder sizes on, a list sorted by Size ranks folders by them
        if (folderSizes != null && sort.Key == SortKey.Size) return FolderSizeRanking.Sorted(shown, sort, folderSizes, foldersFirst, names);
        return ExplorerOrder.Sorted(shown, sort, foldersFirst, names);
    }
}
