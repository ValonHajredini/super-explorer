namespace SuperExplorer.Core.Tests;

/// <summary>Pane navigation and history (the Mac's PaneStateTests, on Windows paths).</summary>
public class PaneStateTests
{
    [Fact]
    public void StartsOnItsFolderWithNoHistoryToWalk()
    {
        var pane = new PaneState(@"C:\Users\me");
        Assert.Equal(@"C:\Users\me", pane.Path);
        Assert.False(pane.CanGoBack);
        Assert.False(pane.CanGoForward);
        Assert.True(pane.CanGoUp);
        Assert.Empty(pane.Selection);
    }

    [Fact]
    public void NavigateAddsHistoryAndBackForwardWalkIt()
    {
        var pane = new PaneState(@"C:\a");
        pane.Navigate(@"C:\a\b");
        pane.Navigate(@"C:\a\b\c");
        Assert.Equal(@"C:\a\b\c", pane.Path);
        Assert.True(pane.CanGoBack);
        Assert.False(pane.CanGoForward);
        Assert.True(pane.GoBack());
        Assert.Equal(@"C:\a\b", pane.Path);
        Assert.True(pane.GoBack());
        Assert.Equal(@"C:\a", pane.Path);
        Assert.False(pane.GoBack()); // at the start
        Assert.True(pane.GoForward());
        Assert.Equal(@"C:\a\b", pane.Path);
        Assert.True(pane.CanGoForward);
    }

    [Fact]
    public void NavigatingAfterBackDropsTheForwardHistory()
    {
        var pane = new PaneState(@"C:\a");
        pane.Navigate(@"C:\a\b");
        pane.Navigate(@"C:\a\c");
        pane.GoBack();
        pane.Navigate(@"C:\a\d");
        Assert.False(pane.CanGoForward);
        Assert.Equal([@"C:\a", @"C:\a\b", @"C:\a\d"], pane.History);
    }

    [Fact]
    public void NavigatingToTheCurrentFolderAddsNoHistory()
    {
        var pane = new PaneState(@"C:\a");
        pane.Navigate(@"C:\a");
        pane.Navigate(@"C:\a\");   // a trailing backslash is the same folder
        pane.Navigate(@"c:\A");    // and so is another case
        pane.Navigate(@"C:/a");
        Assert.Equal([@"C:\a"], pane.History);
        Assert.False(pane.CanGoBack);
    }

    [Fact]
    public void ReplaceRewritesTheCurrentEntry()
    {
        var pane = new PaneState(@"C:\a");
        pane.Navigate(@"C:\a\b");
        pane.Navigate(@"C:\moved", replace: true);
        Assert.Equal([@"C:\a", @"C:\moved"], pane.History);
        Assert.Equal(@"C:\moved", pane.Path);
    }

    [Fact]
    public void GoUpSelectsTheFolderWeCameFrom()
    {
        var pane = new PaneState(@"C:\a\b\c");
        Assert.True(pane.GoUp());
        Assert.Equal(@"C:\a\b", pane.Path);
        Assert.Equal([@"C:\a\b\c"], pane.Selection);
        Assert.True(pane.CanGoBack); // up is a navigation: Back returns
        pane.GoBack();
        Assert.Equal(@"C:\a\b\c", pane.Path);
        Assert.Empty(pane.Selection);
    }

    [Fact]
    public void GoUpStopsAtTheDriveRoot()
    {
        var pane = new PaneState(@"C:\top");
        Assert.True(pane.GoUp());
        Assert.Equal(@"C:\", pane.Path);
        Assert.False(pane.CanGoUp);
        Assert.False(pane.GoUp());
        Assert.Equal(@"C:\", pane.Path);
        var share = new PaneState(@"\\server\share\x");
        Assert.True(share.GoUp());
        Assert.False(share.GoUp());
        Assert.Equal(@"\\server\share", share.Path);
    }

    [Fact]
    public void NavigateAppliesSelectAndClearsOtherwise()
    {
        var pane = new PaneState(@"C:\a");
        pane.SetSelection([@"C:\a\x"]);
        pane.Navigate(@"C:\a\b", select: [@"C:\a\b\file"]);
        Assert.Equal([@"C:\a\b\file"], pane.Selection);
        Assert.Equal(@"C:\a\b\file", pane.Anchor);
        pane.Navigate(@"C:\a\b\c");
        Assert.Empty(pane.Selection);
        Assert.Null(pane.Anchor);
    }

    [Fact]
    public void BackAndForwardBringTheSelectionBackAsItWasLeft()
    {
        var pane = new PaneState(@"C:\a");
        pane.SetSelection([@"C:\a\x", @"C:\a\y"], anchor: @"C:\a\x");
        pane.Navigate(@"C:\a\b");
        pane.SetSelection([@"C:\a\b\z"]);
        pane.GoBack();
        Assert.Equal([@"C:\a\x", @"C:\a\y"], pane.Selection);
        Assert.Equal(@"C:\a\x", pane.Anchor);
        pane.GoForward();
        Assert.Equal([@"C:\a\b\z"], pane.Selection);
    }

    [Fact]
    public void TheHistoryIsCappedAndDropsItsOldestEntries()
    {
        var pane = new PaneState(@"C:\0");
        for (var i = 1; i <= PaneState.HistoryLimit + 25; i++) pane.Navigate($@"C:\{i}");
        Assert.Equal(PaneState.HistoryLimit, pane.History.Count);
        Assert.Equal(PaneState.HistoryLimit - 1, pane.HistoryIndex);
        Assert.Equal($@"C:\{PaneState.HistoryLimit + 25}", pane.Path);
        Assert.Equal(@"C:\26", pane.History[0]);
    }
}

/// <summary>Browser state: tabs and panes.</summary>
public class BrowserStateTests
{
    [Fact]
    public void StartsWithOneTabAndOnePane()
    {
        var s = new BrowserState(@"C:\Users\me");
        Assert.Single(s.Tabs);
        Assert.Single(s.ActiveTab.Panes);
        Assert.Equal(@"C:\Users\me", s.ActivePane.Path);
        Assert.Equal("list", s.ActivePane.ViewMode);
    }

    [Fact]
    public void ActionsTargetTheirPane()
    {
        var s = new BrowserState(@"C:\a");
        var id = s.ActivePane.Id;
        s.Navigate(id, @"C:\a\b");
        s.SetSelection(id, [@"C:\a\b\x", @"C:\a\b\y"]);
        Assert.Equal(@"C:\a\b", s.ActivePane.Path);
        Assert.Equal(2, s.ActivePane.Selection.Count);
        Assert.True(s.GoBack(id));
        Assert.Equal(@"C:\a", s.ActivePane.Path);
        Assert.Empty(s.ActivePane.Selection);
        Assert.True(s.GoForward(id));
        Assert.True(s.GoUp(id));
        Assert.Equal(@"C:\a", s.ActivePane.Path);
        Assert.Equal([@"C:\a\b"], s.ActivePane.Selection);
    }

    [Fact]
    public void TabsOpenActivateAndTheLastOneStays()
    {
        var s = new BrowserState(@"C:\a");
        var first = s.ActiveTabId;
        var second = s.OpenTab(@"C:\b");
        Assert.Equal(2, s.Tabs.Count);
        Assert.Equal(second, s.ActiveTabId);
        Assert.Equal(@"C:\b", s.ActivePane.Path);
        Assert.True(s.CloseTab(second));
        Assert.Single(s.Tabs);
        Assert.Equal(first, s.ActiveTabId);
        Assert.False(s.CloseTab(first)); // never closes the last one
        Assert.Single(s.Tabs);
    }

    [Fact]
    public void NewTabsCopyViewModeSortAndHiddenFlag()
    {
        var s = new BrowserState(@"C:\a");
        var id = s.ActivePane.Id;
        s.SetViewMode(id, "icon");
        s.SetSort(id, new SortSpec(SortKey.Size, false));
        s.SetShowHidden(id, true);
        s.OpenTab(@"C:\b");
        Assert.Equal("icon", s.ActivePane.ViewMode);
        Assert.Equal(new SortSpec(SortKey.Size, false), s.ActivePane.Sort);
        Assert.True(s.ActivePane.ShowHidden);
    }

    [Fact]
    public void UnknownPaneIdsAreIgnored()
    {
        var s = new BrowserState(@"C:\a");
        var nobody = new PaneId("nope");
        Assert.False(s.Navigate(nobody, @"C:\zzz"));
        Assert.False(s.GoBack(nobody));
        Assert.False(s.GoUp(nobody));
        Assert.False(s.SetShowHidden(nobody, true));
        Assert.False(s.ActivatePane(nobody));
        Assert.Equal(@"C:\a", s.ActivePane.Path);
        Assert.Single(s.ActivePane.History);
    }
}
