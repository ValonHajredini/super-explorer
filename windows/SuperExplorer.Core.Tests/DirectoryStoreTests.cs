namespace SuperExplorer.Core.Tests;

public class DirectoryStoreTests
{
    private const string Root = @"C:\t";

    private sealed class FakeLister : IDirectoryLister
    {
        public Dictionary<string, List<string>> Folders { get; } = new(PathUtil.Comparer) { [Root] = ["a", "b"] };
        public Dictionary<string, TaskCompletionSource> Held { get; } = new(PathUtil.Comparer);
        public int Listings;

        public async Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default)
        {
            Interlocked.Increment(ref Listings);
            if (Held.TryGetValue(folder, out var gate)) await gate.Task;
            return Folders.TryGetValue(folder, out var names)
                ? new DirectoryListing(folder, names.Select(n => new FileEntry { Path = PathUtil.Combine(folder, n), Name = n }).ToList())
                : new DirectoryListing(folder, [], 3, "gone");
        }
    }

    private sealed class FakeWatcher : IFolderWatcher
    {
        public readonly List<(string Folder, Action<bool> Changed)> Open = [];
        public int Made;

        public IDisposable? Watch(string folder, Action<bool> changed)
        {
            var watch = (folder, changed);
            lock (Open) { Open.Add(watch); Made++; }
            return new Closer(() => { lock (Open) Open.Remove(watch); });
        }

        public void Change(bool lost = false)
        {
            (string, Action<bool> Changed)[] now;
            lock (Open) now = Open.ToArray();
            foreach (var watch in now) watch.Changed(lost);
        }

        private sealed class Closer(Action close) : IDisposable
        {
            public void Dispose() => close();
        }
    }

    private static async Task Until(Func<bool> condition)
    {
        for (var i = 0; i < 500 && !condition(); i++) await Task.Delay(10);
        Assert.True(condition());
    }

    private static (BrowserModel Model, PaneEntries Pane, FakeLister Lister, FakeWatcher Watcher, DirectoryStore Store) Make()
    {
        var lister = new FakeLister();
        var watcher = new FakeWatcher();
        var store = new DirectoryStore(lister, watcher, capacity: 2);
        var model = new BrowserModel(new BrowserState(Root), store);
        return (model, model.Entries(model.ActivePane.Id), lister, watcher, store);
    }

    private static IEnumerable<string> Names(PaneEntries pane) => pane.Entries.Select(e => e.Name);

    [Fact]
    public async Task AChangeOnDiskIsListedAgain()
    {
        var (model, pane, lister, watcher, _) = Make();
        await model.StartAsync();
        lister.Folders[Root] = ["a", "b", "c"];
        watcher.Change();
        await Until(() => Names(pane).SequenceEqual(["a", "b", "c"]));
    }

    [Fact]
    public async Task ASelectedItemThatIsDeletedLeavesTheSelection()
    {
        var (model, pane, lister, watcher, _) = Make();
        await model.StartAsync();
        model.SetSelection(model.ActivePane.Id, [@"C:\t\a", @"C:\t\b"]);
        lister.Folders[Root] = ["B"]; // renamed in case only and "a" deleted
        watcher.Change();
        await Until(() => Names(pane).SequenceEqual(["B"]));
        Assert.Equal([@"C:\t\b"], model.ActivePane.Selection, PathUtil.Comparer);
    }

    [Fact]
    public async Task ANoticeThatChangesNothingTellsTheViewsNothing()
    {
        var (model, pane, lister, watcher, _) = Make();
        await model.StartAsync();
        var told = 0;
        pane.Changed += () => told++;
        watcher.Change();
        await Until(() => lister.Listings == 2);
        await Task.Delay(100);
        Assert.Equal(0, told);
    }

    [Fact]
    public async Task TwoPanesShareOneListingAndOneWatchWhichGoesWithTheLastOfThem()
    {
        var lister = new FakeLister();
        var watcher = new FakeWatcher();
        var store = new DirectoryStore(lister, watcher);
        var first = new PaneEntries(new PaneState(Root), store);
        var second = new PaneEntries(new PaneState(@"c:\T"), store);
        await first.UpdateAsync();
        await second.UpdateAsync();
        Assert.Equal(1, watcher.Made);
        Assert.Equal(1, store.WatchedCount);
        lister.Folders[Root] = ["z"];
        watcher.Change();
        await Until(() => Names(first).SequenceEqual(["z"]) && Names(second).SequenceEqual(["z"]));
        first.Dispose();
        Assert.Single(watcher.Open);
        second.Dispose();
        await Until(() => watcher.Open.Count == 0);
    }

    [Fact]
    public async Task LeavingAFolderStopsWatchingItAndComingBackShowsItAtOnceThenCorrectsIt()
    {
        var (model, pane, lister, watcher, store) = Make();
        lister.Folders[@"C:\t\sub"] = ["s"];
        await model.StartAsync();
        var id = model.ActivePane.Id;
        await model.NavigateAsync(id, @"C:\t\sub");
        await Until(() => watcher.Open.Select(w => w.Folder).SequenceEqual([@"C:\t\sub"]));

        lister.Folders[Root] = ["a", "new"];
        var gate = lister.Held[Root] = new TaskCompletionSource();
        var back = model.NavigateAsync(id, Root, select: [@"C:\t\new"]);
        await Until(() => Names(pane).SequenceEqual(["a", "b"])); // remembered, while the listing is still under way
        Assert.Equal([@"C:\t\new"], model.ActivePane.Selection); // a remembered listing decides nothing
        gate.SetResult();
        await back;
        Assert.Equal(["a", "new"], Names(pane));
        Assert.Equal([@"C:\t\new"], model.ActivePane.Selection);
        Assert.Equal(1, store.WatchedCount);
    }

    [Fact]
    public async Task AWatchThatStopsWorkingIsReplacedAndAFolderThatWentSaysSo()
    {
        var (model, pane, lister, watcher, store) = Make();
        await model.StartAsync();
        watcher.Change(lost: true);
        await Until(() => watcher.Made == 2 && watcher.Open.Count == 1);
        lister.Folders.Remove(Root);
        watcher.Change(lost: true);
        await Until(() => pane.State == LoadState.Failed);
        Assert.Equal(FolderErrorKind.Gone, pane.Error!.Kind);
        Assert.Equal(0, store.WatchedCount);
    }
}
