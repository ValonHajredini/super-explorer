namespace SuperExplorer.Core.Tests;

public class PaneModelTests
{
    /// <summary>Answers from a dictionary; a folder in <see cref="Held"/> answers when the test lets it.</summary>
    private sealed class FakeLister : IDirectoryLister
    {
        public Dictionary<string, List<FileEntry>> Folders { get; } = new(PathUtil.Comparer);
        public Dictionary<string, TaskCompletionSource> Held { get; } = new(PathUtil.Comparer);
        public int Listings;

        public async Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default)
        {
            Listings++;
            if (Held.TryGetValue(folder, out var gate)) await gate.Task; // ignores cancel: a late answer must be dropped by the pane
            return Folders.TryGetValue(folder, out var rows)
                ? new DirectoryListing(folder, rows.ToList())
                : new DirectoryListing(folder, [], 5, "Access is denied.");
        }
    }

    private static FileEntry File(string folder, string name, bool hidden = false) =>
        new() { Path = PathUtil.Combine(folder, name), Name = name, IsHidden = hidden, Size = 1 };

    private static FileEntry Folder(string folder, string name) =>
        new() { Path = PathUtil.Combine(folder, name), Name = name, IsDirectory = true };

    private const string Root = @"C:\t";

    private static (BrowserModel, FakeLister) Make()
    {
        var lister = new FakeLister();
        lister.Folders[Root] = [File(Root, "file10"), File(Root, "secret", hidden: true), File(Root, "file2"), Folder(Root, "Zed")];
        lister.Folders[@"C:\t\Zed"] = [File(@"C:\t\Zed", "inner")];
        return (new BrowserModel(new BrowserState(Root), lister), lister);
    }

    private static IEnumerable<string> Names(BrowserModel model) => model.Entries(model.ActivePane.Id).Entries.Select(e => e.Name);

    [Fact]
    public async Task ListsSortedWithoutHiddenItems()
    {
        var (model, _) = Make();
        await model.StartAsync();
        Assert.Equal(["Zed", "file2", "file10"], Names(model));
        Assert.Equal(LoadState.Loaded, model.Entries(model.ActivePane.Id).State);
    }

    [Fact]
    public async Task HiddenItemsComeAndGoWithoutListingAgainAndLeaveTheSelection()
    {
        var (model, lister) = Make();
        await model.StartAsync();
        var id = model.ActivePane.Id;
        await model.SetShowHiddenAsync(id, true);
        Assert.Equal(["Zed", "file2", "file10", "secret"], Names(model));
        model.SetSelection(id, [@"C:\t\secret", @"C:\t\file2"]);
        await model.SetShowHiddenAsync(id, false);
        Assert.Equal(["Zed", "file2", "file10"], Names(model));
        Assert.Equal([@"C:\t\file2"], model.ActivePane.Selection);
        Assert.Equal(1, lister.Listings);
    }

    [Fact]
    public async Task ASlowFolderLeftBehindNeverOverwritesTheOneShown()
    {
        var (model, lister) = Make();
        await model.StartAsync();
        var id = model.ActivePane.Id;
        var gate = lister.Held[@"C:\t\Zed"] = new TaskCompletionSource();
        var slow = model.NavigateAsync(id, @"C:\t\Zed");
        Assert.Empty(Names(model)); // the old folder's rows go at once
        Assert.Equal(LoadState.Loading, model.Entries(id).State);
        await model.NavigateAsync(id, Root);
        gate.SetResult();
        await slow;
        Assert.Equal(["Zed", "file2", "file10"], Names(model));
    }

    [Fact]
    public async Task AnUnreadableFolderIsASentence()
    {
        var (model, _) = Make();
        var id = model.ActivePane.Id;
        await model.NavigateAsync(id, @"C:\t\Locked");
        var entries = model.Entries(id);
        Assert.Equal(LoadState.Failed, entries.State);
        Assert.Equal("You don’t have permission to open “Locked”.", entries.Error!.Message);
        Assert.Empty(entries.Entries);
    }

    [Fact]
    public async Task ReloadKeepsTheSelectionOfWhatIsStillThere()
    {
        var (model, lister) = Make();
        await model.StartAsync();
        var id = model.ActivePane.Id;
        model.SetSelection(id, [@"C:\t\file2", @"C:\t\file10"]);
        lister.Folders[Root].RemoveAll(e => e.Name == "file10");
        await model.ReloadAsync(id);
        Assert.Equal(["Zed", "file2"], Names(model));
        Assert.Equal(["file2"], model.SelectedEntries(id).Select(e => e.Name));
    }

    [Fact]
    public void OpenEntersOneFolderAndOpensFiles()
    {
        var folder = Folder(Root, "Zed");
        var file = File(Root, "a.txt");
        Assert.Equal(folder.Path, OpenPlan.For([folder]).Enter);
        Assert.Empty(OpenPlan.For([folder]).Files);
        var mixed = OpenPlan.For([folder, file]);
        Assert.Null(mixed.Enter);
        Assert.Equal([file.Path], mixed.Files);
        Assert.Empty(OpenPlan.For(Enumerable.Range(0, 16).Select(i => File(Root, $"f{i}")).ToList()).Files);
        Assert.Null(OpenPlan.For([]).Enter);
    }
}
