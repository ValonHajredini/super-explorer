namespace SuperExplorer.Core;

/// <summary>What "Open" does with a selection: enter one folder, or open files in their apps.</summary>
public sealed record OpenPlan(string? Enter, IReadOnlyList<string> Files)
{
    /// <summary>More files at once than this are not opened (Explorer stops at 15 too): a stray Ctrl+A and Enter must not start a hundred apps.</summary>
    public const int FileLimit = 15;

    /// <summary>
    /// One folder is entered. Otherwise the selected files open (none when there are more than <see cref="FileLimit"/>) and folders
    /// among them are left alone; folders alone enter the first one (new tabs for the others come with tabs).
    /// </summary>
    public static OpenPlan For(IReadOnlyList<FileEntry> selection)
    {
        var files = selection.Where(e => !e.IsDirectory).Select(e => e.Path).ToList();
        if (files.Count == 0) return new OpenPlan(selection.FirstOrDefault()?.Path, []);
        return new OpenPlan(null, files.Count > FileLimit ? [] : files);
    }
}
