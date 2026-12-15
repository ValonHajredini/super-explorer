using Microsoft.UI.Dispatching;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Groups;

/// <summary>
/// The app's one set of groups (<c>settings\groups.json</c>); every window and tab shows the same groups. UI thread; the disk is asked
/// off it. A folder is tracked by its NTFS file id (made in the background right after it joined, looked up again every few seconds
/// while a window is open); a rename, move or delete made in the app arrives through the file journal and is folded in at once.
/// </summary>
internal sealed class GroupsStore
{
    private static GroupsStore? shared;
    public static GroupsStore For(AppServices services) => shared ??= new GroupsStore(services);

    private readonly AppServices services;
    private readonly string path;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private bool refreshing, again;

    private GroupsStore(AppServices services)
    {
        this.services = services;
        path = SettingsText.PathFor(services.Environment.UserData, "groups");
        Book = GroupBook.FromJson(SettingsText.Read(path));
        services.Journal.Recorded += entry => queue.TryEnqueue(() => Followed(entry));
        _ = RefreshAsync();
    }

    public GroupBook Book { get; private set; }
    /// <summary>The groups whose own folder cannot be found, or whose folders are all out of reach (a drive that is not there).</summary>
    public IReadOnlySet<string> Away { get; private set; } = new HashSet<string>();
    public event Action? Changed;
    /// <summary>How often the folders were looked up (tests).</summary>
    public int Lookups { get; private set; }

    public bool IsAway(string id) => Away.Contains(id);

    // MARK: changing

    public FolderGroup Create(string parent, IReadOnlyList<string> folders, string? name = null)
    {
        var made = Book.Create(Guid.NewGuid().ToString("N")[..12], name ?? "", Book.SuggestedColor(parent), parent, folders);
        Saved();
        _ = RefreshAsync(); // the folders' ids, in the background
        return made;
    }

    public void Rename(string id, string name) { if (Book.Rename(id, name)) Saved(); }
    public void Recolor(string id, GroupColor color) { if (Book.Recolor(id, color)) Saved(); }
    public void SetShowInSidebar(string id, bool show) { if (Book.SetShowInSidebar(id, show)) Saved(); }
    public void Ungroup(string id) { if (Book.Ungroup(id)) Saved(); }
    public void RemoveFolder(string id, string folder) { if (Book.RemoveFolder(id, folder)) Saved(); }

    public void AddFolders(string id, IEnumerable<string> folders)
    {
        if (Book.AddFolders(id, folders.Select(f => new GroupFolder(f))).Count == 0) return;
        Saved();
        _ = RefreshAsync();
    }

    private void Saved()
    {
        SettingsText.Write(path, Book.ToJson());
        Changed?.Invoke();
    }

    // MARK: following moves made in the app

    private void Followed(JournalEntry entry)
    {
        bool changed;
        switch (entry.Op)
        {
            case JournalOp.Move or JournalOp.Rename:
                var moves = entry.Items.Where(i => i.From != null && i.To != null).Select(i => new PathMove(i.From!, i.To!)).ToList();
                if (moves.Count == 0) return;
                changed = Book.Rebase(p => GroupMoves.Rebase(p, moves));
                break;
            case JournalOp.Recycle or JournalOp.Delete:
                changed = Book.Forget(entry.Items.Where(i => i.From != null).Select(i => i.From!));
                break;
            default:
                return;
        }
        if (changed) Saved();
    }

    // MARK: finding the folders again

    /// <summary>Looks for every folder again: a renamed or moved one is followed, one that is gone leaves its group, a missing id is made.</summary>
    public async Task RefreshAsync()
    {
        if (refreshing)
        {
            again = true;
            return;
        }
        refreshing = true;
        try
        {
            do
            {
                again = false;
                await LookAsync();
            }
            while (again);
        }
        finally { refreshing = false; }
    }

    private async Task LookAsync()
    {
        var groups = Book.Groups.Select(g => g.Clone()).ToList();
        if (groups.Count == 0)
        {
            if (Away.Count > 0)
            {
                Away = new HashSet<string>();
                Changed?.Invoke();
            }
            return;
        }
        Lookups++;
        var bin = services.TestRecycleBin;
        var lookup = await Task.Run(() => GroupResolver.LookUp(groups, Probe, FolderIdentity.Of, FolderIdentity.PathOf,
            p => PinnedFolders.IsInRecycleBin(p, bin)));
        var changed = Book.Apply(lookup);
        var away = Book.Groups.Where(g => lookup.MissingParents.Contains(GroupBook.Key(g.Parent))
            || (g.Folders.Count > 0 && g.Folders.All(f => lookup.Folders.TryGetValue(GroupBook.Key(f.Path), out var r)
                && r is GroupFolderResolution.Unreachable))).Select(g => g.Id).ToHashSet();
        var awayChanged = !away.SetEquals(Away);
        Away = away;
        if (changed) SettingsText.Write(path, Book.ToJson());
        if (changed || awayChanged) Changed?.Invoke();
    }

    /// <summary>Is there a folder at this path? "Unknown" when it cannot be asked (no permission, a drive that is not ready).</summary>
    internal static GroupResolver.Probe Probe(string folder)
    {
        try
        {
            return File.GetAttributes(PathUtil.ForApi(folder)).HasFlag(FileAttributes.Directory) ? GroupResolver.Probe.Folder : GroupResolver.Probe.Missing;
        }
        catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { return GroupResolver.Probe.Missing; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return GroupResolver.Probe.Unknown;
        }
    }
}
