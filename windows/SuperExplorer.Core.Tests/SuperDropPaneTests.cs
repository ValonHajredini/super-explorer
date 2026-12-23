using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

/// <summary>The Super Drop map is a pane that lists no folder and runs no shell: which questions it answers how.</summary>
public sealed class SuperDropPaneTests
{
    private const string L = PaneViewModes.List;
    private const string T = PaneViewModes.Terminal;
    private const string M = PaneViewModes.SuperDrop;

    private static TabState Tab(params string[] modes) => TabAt(0, modes);

    private static TabState TabAt(int active, params string[] modes)
    {
        var panes = modes.Select((mode, i) => new PaneState($@"C:\p{i}", mode)).ToList();
        var layout = panes.Count switch { 1 => TabLayout.Single, 2 => TabLayout.Right, _ => TabLayout.Quad };
        return new TabState(panes, panes[active].Id, layout: layout);
    }

    private static string Modes(TabState tab) => string.Join(",", tab.Panes.Select(p => p.ViewMode));

    [Fact]
    public void TheModeNamesTheTwoQuestions()
    {
        var map = new PaneState(@"C:\a", M);
        var shell = new PaneState(@"C:\a", T);
        var files = new PaneState(@"C:\a", L);
        Assert.True(map.IsSuperDrop);
        Assert.False(map.IsTerminal);
        Assert.False(map.ListsFolder);
        Assert.True(shell.IsTerminal);
        Assert.False(shell.IsSuperDrop);
        Assert.False(shell.ListsFolder);
        Assert.True(files.ListsFolder && !files.IsTerminal && !files.IsSuperDrop);
        Assert.Equal("Super Drop", map.Title);
        Assert.Equal("a", files.Title);
    }

    [Theory]
    [InlineData("list", true)]
    [InlineData("icon", true)]
    [InlineData("gallery", true)]
    [InlineData("terminal", false)]
    [InlineData("superdrop", false)]
    public void OnlyFolderViewsAreChoosable(string mode, bool folder) => Assert.Equal(folder, PaneViewModes.IsFolderView(mode));

    [Fact]
    public void AMapIsNoTerminal()
    {
        var tab = Tab(L, M);
        Assert.False(tab.HasTerminal);
        Assert.Null(tab.FollowTarget(tab.Panes[1].Id));
        Assert.Null(tab.NearestTerminal(tab.Panes[0].Id));
        Assert.Empty(tab.TerminalsEndedBy(TabLayout.Single));
        Assert.Null(tab.TerminalIn(@"C:\p1"));
    }

    [Fact]
    public void AMapBesideAFilePaneSendsFolderQuestionsToIt()
    {
        var tab = Tab(M, L);
        Assert.Equal(tab.Panes[1].Id, tab.FilePaneNear(tab.Panes[0].Id));
        Assert.Equal(tab.Panes[1].Id, tab.RevealFilePane(tab.Panes[0].Id)!.Value.Id);
        Assert.Equal("superdrop,list", Modes(tab)); // the map stays where it was
    }

    [Fact]
    public void ALoneMapBecomesAListAgainWhenAskedToShowAFolder()
    {
        var tab = Tab(M);
        var id = tab.Panes[0].Id;
        Assert.Null(tab.FilePaneNear(id));
        var shown = tab.RevealFilePane(id)!.Value;
        Assert.Equal(id, shown.Id);
        Assert.Equal("list", Modes(tab));
    }

    [Fact]
    public void AMapBesideOnlyTerminalsBecomesAListToo()
    {
        var tab = Tab(M, T);
        var shown = tab.RevealFilePane(tab.Panes[0].Id)!.Value;
        Assert.Equal(tab.Panes[0].Id, shown.Id);
        Assert.Equal("list,terminal", Modes(tab));
    }

    [Fact]
    public async Task NavigatingAMapBesideAFilePaneGoesToTheFilePane()
    {
        var model = ModelOf(M, L);
        var map = model.ActiveTab.Panes[0].Id;
        var files = model.ActiveTab.Panes[1].Id;
        Assert.Equal(files, model.FilePane(map));
        await model.NavigateAsync(map, @"C:\elsewhere");
        Assert.Equal(@"C:\elsewhere", model.State.Pane(files)!.Path);
        Assert.True(model.State.Pane(map)!.IsSuperDrop);
        Assert.Equal(files, model.ActiveTab.ActivePaneId);
    }

    [Fact]
    public async Task NavigatingALoneMapMakesItAListAgain()
    {
        var model = ModelOf(M);
        var map = model.ActiveTab.Panes[0].Id;
        await model.NavigateAsync(map, @"C:\elsewhere");
        var pane = model.State.Pane(map)!;
        Assert.Equal(PaneViewModes.List, pane.ViewMode);
        Assert.Equal(@"C:\elsewhere", pane.Path);
    }

    [Fact]
    public void AMapIsNeverTurnedIntoATerminal()
    {
        var tab = Tab(L, M, L);
        var placed = tab.PlaceTerminal(@"C:\x", tab.Panes[0].Id)!.Value;
        Assert.Contains(M, tab.Panes.Select(p => p.ViewMode));
        Assert.Equal("terminal", tab.Panes.First(p => p.Id == placed.Id).ViewMode);
        Assert.Equal(1, tab.Panes.Count(p => p.IsSuperDrop));
    }

    [Fact]
    public void ANewPaneNextToAMapIsAFilePane()
    {
        var tab = Tab(M);
        tab.SetLayout(TabLayout.Right);
        Assert.Equal("superdrop,list", Modes(tab));
    }

    [Fact]
    public void ANewTabDoesNotCopyTheMapOrATerminal()
    {
        foreach (var mode in new[] { M, T })
        {
            var state = new BrowserState(@"C:\a", mode, false);
            state.OpenTab(@"C:\b");
            Assert.Equal(PaneViewModes.List, state.Tabs.Last().ActivePane.ViewMode);
        }
    }

    [Fact]
    public void TheSessionKeepsTheMap()
    {
        var state = new BrowserState(@"C:\a", M, false);
        var saved = state.SessionSnapshot();
        var back = BrowserState.Restore(SessionSnapshot.FromJson(new SessionSnapshot([new SessionWindow(new WindowFrame(0, 0, 800, 600), false, 0, [saved])]).ToJson())!.Windows[0].Tabs[0])!;
        Assert.True(back.ActivePane.IsSuperDrop);
        Assert.Equal(@"C:\a", back.ActivePane.Path);
    }

    // the active pane is the map: that is the one the user is looking at
    private static BrowserModel ModelOf(params string[] modes)
    {
        var panes = modes.Select((mode, i) => new SessionPane($@"C:\p{i}", [$@"C:\p{i}"], 0, [], null, mode, SortSpec.Default, false)).ToList();
        var layout = panes.Count switch { 1 => "single", 2 => "right", _ => "quad" };
        var state = BrowserState.Restore(new SessionTab(layout, Array.IndexOf(modes, M), panes))!;
        return new BrowserModel(state, new EmptyLister());
    }

    private sealed class EmptyLister : IDirectoryLister
    {
        public Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default) =>
            Task.FromResult(new DirectoryListing(folder, []));
    }
}
