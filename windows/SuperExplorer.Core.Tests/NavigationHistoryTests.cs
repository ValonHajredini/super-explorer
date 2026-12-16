namespace SuperExplorer.Core.Tests;

/// <summary>w_04 · Back and Forward bring a folder back as it was left.</summary>
public class NavigationHistoryTests
{
    private static ScrollState Scroll(string name, double offset = 0, double y = 0) => new("list", @"C:\a\" + name, offset, y);

    [Fact]
    public void TheScrollPositionComesBackWithItsEntry()
    {
        var pane = new PaneState(@"C:\a");
        pane.RecordScroll(Scroll("row40", -6, 1234));
        pane.Navigate(@"C:\a\b");
        Assert.Null(pane.RememberedScroll); // a folder walked into starts at the top
        pane.RecordScroll(Scroll("deep"));
        pane.GoBack();
        Assert.Equal(Scroll("row40", -6, 1234), pane.RememberedScroll);
        pane.GoForward();
        Assert.Equal(Scroll("deep"), pane.RememberedScroll);
    }

    [Fact]
    public void WalkingIntoAFolderAgainOrReplacingItForgets()
    {
        var pane = new PaneState(@"C:\a");
        pane.Navigate(@"C:\a\b");
        pane.RecordScroll(Scroll("seen"));
        pane.GoBack();
        pane.Navigate(@"C:\a\b");
        Assert.Null(pane.RememberedScroll);
        pane.RecordScroll(Scroll("x"));
        pane.Navigate(@"C:\moved", replace: true);
        Assert.Null(pane.RememberedScroll);
    }

    [Fact]
    public void MenusListTheNearestFolderFirstAndAPickWalksStraightThere()
    {
        var pane = new PaneState(@"C:\a");
        foreach (var name in new[] { "b", "c", "d" }) pane.Navigate(@"C:\a\" + name);
        Assert.Equal([2, 1, 0], pane.BackItems().Select(i => i.Index));
        Assert.Equal([@"C:\a\c", @"C:\a\b", @"C:\a"], pane.BackItems().Select(i => i.Path));
        Assert.Empty(pane.ForwardItems());
        Assert.True(pane.Go(0));
        Assert.Equal([1, 2, 3], pane.ForwardItems().Select(i => i.Index));
        Assert.Single(pane.ForwardItems(limit: 1));
        Assert.False(pane.Go(0));
        Assert.False(pane.Go(9));
    }

    [Fact]
    public void RestorationWaitsForTheRowsAndHappensOnce()
    {
        var restoration = new ScrollRestoration();
        var saved = Scroll("x", 3, 30);
        restoration.FolderChanged(@"C:\a", saved, "list");
        Assert.True(restoration.IsPending);
        Assert.Null(restoration.Settle(rowsAreIn: false));
        restoration.FolderChanged(@"c:\A", null, "list"); // the same folder again changes nothing
        Assert.Equal(saved, restoration.Settle(rowsAreIn: true)!.State);
        Assert.Null(restoration.Settle(rowsAreIn: true));
        Assert.False(restoration.IsPending);
    }

    [Fact]
    public void AnotherViewsPositionOrNoneMeansTheTop()
    {
        var restoration = new ScrollRestoration();
        restoration.FolderChanged(@"C:\a", Scroll("x"), "icons");
        Assert.Null(restoration.Settle(true)!.State);
        restoration.FolderChanged(@"C:\b", null, "list");
        Assert.Null(restoration.Settle(true)!.State);
    }

    [Fact]
    public async Task TheModelAsksTheViewBeforeItLeavesAndListsWhereItGoes()
    {
        var model = new BrowserModel(new BrowserState(@"C:\a"), new EmptyLister());
        var id = model.ActivePane.Id;
        var asked = 0;
        model.SetScrollSaver(id, () => Scroll("top", 0, ++asked));
        await model.StartAsync();
        await model.NavigateAsync(id, @"C:\a\b");
        await model.GoBackAsync(id);
        Assert.Equal(1, model.ActivePane.RememberedScroll!.Offset);
        await model.GoForwardAsync(id);
        Assert.Equal(2, model.ActivePane.RememberedScroll!.Offset);
        await model.GoUpAsync(id);
        Assert.Equal(@"C:\a", model.ActivePane.Path);
        Assert.Equal(LoadState.Loaded, model.Entries(id).State);
        await model.GoToHistoryAsync(id, 0);
        Assert.Equal(0, model.ActivePane.HistoryIndex);
        Assert.Equal(3, model.ActivePane.RememberedScroll!.Offset); // as it was last left
    }

    [Fact]
    public async Task APickOfTheSameFolderStillTellsItsFollowers()
    {
        var model = new BrowserModel(new BrowserState(@"C:\a"), new EmptyLister());
        var id = model.ActivePane.Id;
        await model.StartAsync();
        await model.NavigateAsync(id, @"C:\a\b");
        await model.NavigateAsync(id, @"C:\a");
        var told = 0;
        model.PaneChanged += _ => told++;
        await model.GoToHistoryAsync(id, 0);
        Assert.True(told > 0);
        Assert.False(model.ActivePane.CanGoBack);
    }

    private sealed class EmptyLister : IDirectoryLister
    {
        public Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default) =>
            Task.FromResult(new DirectoryListing(folder, []));
    }
}
