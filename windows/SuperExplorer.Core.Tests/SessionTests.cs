namespace SuperExplorer.Core.Tests;

public class SessionTests
{
    private static readonly WindowFrame Frame = new(10, 20, 900, 600);

    private static SessionPane Saved(
        string path, string[]? history = null, int index = 0, string[]? selection = null, string viewMode = "list") =>
        new(path, history ?? [path], index, selection ?? [], selection?.LastOrDefault(), viewMode, SortSpec.Default, false);

    private static PaneState Pane()
    {
        var state = new BrowserState(@"C:\a", "icon", showHidden: true);
        var id = state.ActivePane.Id;
        state.SetSort(id, new SortSpec(SortKey.Size, false));
        state.Navigate(id, @"C:\a\b");
        state.Navigate(id, @"C:\a\b\c", [@"C:\a\b\c\x.txt"]);
        state.GoBack(id);
        state.SetSelection(id, [@"C:\a\b\n.txt"], @"C:\a\b\n.txt");
        return state.ActivePane;
    }

    [Fact]
    public void APaneComesBackWithFolderHistoryViewSortAndSelection()
    {
        var original = Pane();
        var restored = PaneState.Restore(original.SessionSnapshot());
        Assert.Equal(original.Path, restored.Path);
        Assert.Equal(original.History, restored.History);
        Assert.Equal(original.HistoryIndex, restored.HistoryIndex);
        Assert.True(restored.CanGoBack && restored.CanGoForward);
        Assert.Equal(original.Selection, restored.Selection);
        Assert.Equal(original.Anchor, restored.Anchor);
        Assert.Equal("icon", restored.ViewMode);
        Assert.True(restored.ShowHidden);
        Assert.Equal(new SortSpec(SortKey.Size, false), restored.Sort);
    }

    [Fact]
    public void ATabAndAWholeSessionSurviveJson()
    {
        var state = new BrowserState(@"C:\a");
        state.Navigate(state.ActivePane.Id, @"C:\a\b");
        var tab = state.SessionSnapshot();
        var session = new SessionSnapshot([new SessionWindow(Frame, true, 1, [tab, tab])]);

        var back = SessionSnapshot.FromJson(session.ToJson())!;
        Assert.Equal(session.ToJson(), back.ToJson());
        var window = Assert.Single(back.RestorableWindows);
        Assert.Equal((Frame, true, 1), (window.Frame, window.IsMaximized, window.SelectedTab));
        var restored = BrowserState.Restore(window.Tabs[1])!;
        Assert.Equal(@"C:\a\b", restored.ActivePane.Path);
        Assert.True(restored.ActivePane.CanGoBack);
        Assert.Single(restored.Tabs);
    }

    [Fact]
    public void ARestoredHistoryCanBeWalkedAndRemembersAgain()
    {
        var state = BrowserState.Restore(new SessionTab("single", 0, [Pane().SessionSnapshot()]))!;
        var id = state.ActivePane.Id;
        Assert.True(state.GoForward(id));
        Assert.Equal(@"C:\a\b\c", state.ActivePane.Path);
        Assert.True(state.GoBack(id));
        Assert.Equal([@"C:\a\b\n.txt"], state.ActivePane.Selection);
        Assert.True(state.GoBack(id));
        Assert.Equal(@"C:\a", state.ActivePane.Path);
        state.Navigate(id, @"C:\z");
        Assert.Equal([@"C:\a", @"C:\z"], state.ActivePane.History);
    }

    [Theory]
    [InlineData(new string[0], 0)]
    [InlineData(new[] { @"C:\a", @"C:\a\b" }, 5)]
    [InlineData(new[] { @"C:\a", @"C:\x" }, 1)] // the current entry is not the path
    public void ANonsenseHistoryIsReplacedByJustTheFolder(string[] history, int index)
    {
        var restored = PaneState.Restore(Saved(@"C:\a\b", history, index));
        Assert.Equal([@"C:\a\b"], restored.History);
        Assert.Equal(0, restored.HistoryIndex);
    }

    [Fact]
    public void ALongHistoryIsCappedAroundTheCurrentFolder()
    {
        var state = new BrowserState(@"C:\f0");
        var id = state.ActivePane.Id;
        for (var i = 1; i <= 150; i++) state.Navigate(id, $@"C:\f{i}");
        state.GoBack(id);
        var saved = state.ActivePane.SessionSnapshot();
        Assert.True(saved.History.Count <= 2 * SessionSnapshot.HistoryReach + 1);
        Assert.Equal(@"C:\f149", saved.History[saved.HistoryIndex]);
        var restored = PaneState.Restore(saved);
        Assert.True(restored.CanGoBack && restored.CanGoForward);
    }

    [Fact]
    public void AHugeSelectionIsNotStored()
    {
        var state = new BrowserState(@"C:\big");
        var id = state.ActivePane.Id;
        var names = Enumerable.Range(0, SessionSnapshot.SelectionLimit + 1).Select(i => $@"C:\big\f{i}").ToList();
        state.SetSelection(id, names);
        Assert.Empty(state.ActivePane.SessionSnapshot().Selection);
        state.SetSelection(id, names.Take(SessionSnapshot.SelectionLimit));
        Assert.Equal(SessionSnapshot.SelectionLimit, state.ActivePane.SessionSnapshot().Selection.Count);
    }

    [Fact]
    public void ATabWithoutPanesRestoresToNothingAndTheActivePaneIsClamped()
    {
        Assert.Null(BrowserState.Restore(new SessionTab("single", 0, [])));
        var state = BrowserState.Restore(new SessionTab("single", 7, [Saved(@"C:\a"), Saved(@"C:\b")]))!;
        Assert.Equal(@"C:\a", state.ActivePane.Path);
    }

    [Fact]
    public void ANewerFileOrAWindowWithoutTabsIsNotRestored()
    {
        var tabbed = new SessionWindow(Frame, false, 0, [new SessionTab("single", 0, [Saved(@"C:\a")])]);
        var empty = new SessionWindow(Frame, false, 0, []);
        Assert.Equal([tabbed], new SessionSnapshot([tabbed, empty]).RestorableWindows);
        Assert.Empty(new SessionSnapshot([tabbed], SessionSnapshot.CurrentVersion + 1).RestorableWindows);
    }

    [Fact]
    public void ADamagedFileCannotOpenThousandsOfWindows()
    {
        var tab = new SessionTab("single", 0, [Saved(@"C:\a")]);
        var many = Enumerable.Range(0, SessionSnapshot.MaxWindows + 10)
            .Select(i => new SessionWindow(Frame with { X = i }, false, 0, [tab])).ToList();
        var restorable = new SessionSnapshot(many).RestorableWindows;
        Assert.Equal(SessionSnapshot.MaxWindows, restorable.Count);
        Assert.Equal(many[^1], restorable[^1]); // the frontmost are the ones kept

        var crowded = new SessionWindow(Frame, false, 500, Enumerable.Repeat(tab, SessionSnapshot.MaxTabsPerWindow + 50).ToList());
        var kept = new SessionSnapshot([crowded]).RestorableWindows[0];
        Assert.Equal(SessionSnapshot.MaxTabsPerWindow, kept.Tabs.Count);
        Assert.Equal(SessionSnapshot.MaxTabsPerWindow - 1, kept.ValidSelectedTab);
    }

    [Fact]
    public void AFileFromAnotherVersionKeepsItsWindows()
    {
        // no selection, sort, view or maximised keys, a sort this build cannot read, and keys it has never heard of
        const string json = """
            {"version":1,"windows":[{"frame":{"x":10,"y":20,"width":900,"height":600},
              "tabs":[{"panes":[{"path":"C:\\a\\b","sort":{"key":"FromTheFuture","ascending":"yes"},"futureField":[1,2]}],"future":true},
                      {"panes":[{"path":"C:\\a","history":["C:\\","C:\\a"],"historyIndex":1,"showHidden":true}],"activePane":0}]}]}
            """;
        var window = Assert.Single(SessionSnapshot.FromJson(json)!.RestorableWindows);
        Assert.Equal((2, false, 0), (window.Tabs.Count, window.IsMaximized, window.SelectedTab));
        var first = window.Tabs[0].Panes[0];
        Assert.Equal([@"C:\a\b"], first.History);
        Assert.Equal((SortSpec.Default, "list", false), (first.Sort, first.ViewMode, first.ShowHidden));
        var second = window.Tabs[1].Panes[0];
        Assert.Equal([@"C:\", @"C:\a"], second.History);
        Assert.Equal((1, true), (second.HistoryIndex, second.ShowHidden));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("{")]
    [InlineData("[]")]
    [InlineData("null")]
    [InlineData("""{"version":1}""")]
    [InlineData("""{"version":1,"windows":[{"tabs":[]}]}""")] // what a window cannot come back without is required
    [InlineData("""{"version":1,"windows":[{"frame":{"x":1,"y":1,"width":1,"height":"tall"},"tabs":[]}]}""")]
    [InlineData("""{"version":1,"windows":[{"frame":{"x":1,"y":1,"width":1,"height":1},"tabs":[{"panes":[{}]}]}]}""")]
    public void ADamagedFileReadsAsNothing(string? json) => Assert.Null(SessionSnapshot.FromJson(json));

    [Fact]
    public void TheFileIsReplacedAndAnOlderWriteNeverWins()
    {
        var folder = Directory.CreateTempSubdirectory("se-session-").FullName;
        try
        {
            var file = new SessionFile(folder);
            Assert.Null(file.Read());
            var newer = new SessionSnapshot([new SessionWindow(Frame, false, 0, [new SessionTab("single", 0, [Saved(@"C:\new")])])]);
            file.Write(newer, 2);
            file.Write(new SessionSnapshot([]), 1);
            Assert.Equal(newer.ToJson(), file.Read()!.ToJson());
            Assert.Equal(["session.json"], Directory.GetFiles(Path.GetDirectoryName(file.Path)!).Select(Path.GetFileName));
        }
        finally { Directory.Delete(folder, recursive: true); }
    }
}

public class SessionSanitizerTests
{
    /// <summary>The folders that exist in a test.</summary>
    private static Func<string, bool> Exists(params string[] paths)
    {
        var set = paths.Select(PathUtil.Normalize).ToHashSet(PathUtil.Comparer);
        return path => set.Contains(PathUtil.Normalize(path));
    }

    private static SessionPane Pane(string path, string[]? history = null, int index = 0, string[]? selection = null) =>
        new(path, history ?? [path], index, selection ?? [], selection?.LastOrDefault(), "list", SortSpec.Default, false);

    private static SessionPane Sanitize(SessionPane pane, Func<string, bool> isFolder, string home = @"C:\Users\me", string[]? mounts = null) =>
        SessionSanitizer.Sanitize(pane, home, mounts ?? [], isFolder);

    [Fact]
    public void AFolderThatIsGoneReopensAtItsNearestExistingParent()
    {
        var isFolder = Exists(@"C:\", @"C:\Users", @"C:\Users\me", @"C:\Users\me\Projects");
        Assert.Equal(@"C:\Users\me\Projects", SessionSanitizer.NearestExistingFolder(@"C:\Users\me\Projects\app\src", isFolder));
        Assert.Equal(@"C:\Users\me\Projects", SessionSanitizer.NearestExistingFolder(@"C:\Users\me\Projects", isFolder));
    }

    [Fact]
    public void AnExistingPaneIsLeftAsItIs()
    {
        var saved = Pane(@"C:\a\b", [@"C:\a", @"C:\a\b"], 1, [@"C:\a\b\x"]);
        var result = Sanitize(saved, Exists(@"C:\a", @"C:\a\b"));
        Assert.Equal((saved.Path, saved.HistoryIndex, saved.Anchor), (result.Path, result.HistoryIndex, result.Anchor));
        Assert.Equal(saved.History, result.History);
        Assert.Equal(saved.Selection, result.Selection);
    }

    [Fact]
    public void AVanishedCurrentFolderMovesToTheParentAndDropsTheSelection()
    {
        var saved = Pane(@"C:\a\b\c", [@"C:\a", @"C:\a\b", @"C:\a\b\c"], 2, [@"C:\a\b\c\x"]);
        var result = Sanitize(saved, Exists(@"C:\", @"C:\a", @"C:\a\b"));
        Assert.Equal(@"C:\a\b", result.Path);
        // c became b, which the history already ends with: no repeated entry
        Assert.Equal([@"C:\a", @"C:\a\b"], result.History);
        Assert.Equal(1, result.HistoryIndex);
        Assert.Empty(result.Selection);
        Assert.Null(result.Anchor);
    }

    [Fact]
    public void VanishedHistoryEntriesAreDroppedAndTheIndexFollowsTheCurrentOne()
    {
        var saved = Pane(@"C:\a\c", [@"C:\a", @"C:\gone", @"C:\a\b", @"C:\a\c", @"C:\gone2"], 3);
        var result = Sanitize(saved, Exists(@"C:\", @"C:\a", @"C:\a\b", @"C:\a\c"));
        Assert.Equal([@"C:\a", @"C:\a\b", @"C:\a\c"], result.History);
        Assert.Equal((2, @"C:\a\c"), (result.HistoryIndex, result.Path));
    }

    [Fact]
    public void AFolderOnADriveThatIsGoneReopensAtHome()
    {
        var there = Exists(@"C:\", @"C:\Users\me", @"C:\Data");
        var saved = Pane(@"E:\Photos\2024", [@"C:\Users\me", @"E:\Photos", @"E:\Photos\2024"], 2, [@"E:\Photos\2024\a.jpg"]);
        var result = Sanitize(saved, there);
        Assert.Equal(@"C:\Users\me", result.Path);
        Assert.Equal([@"C:\Users\me"], result.History);
        Assert.Empty(result.Selection);
        // a folder gone from a drive that is still there: its nearest parent, the drive itself if that is all
        Assert.Equal(@"C:\Data", Sanitize(Pane(@"C:\Data\Old\x"), there).Path);
        Assert.Equal(@"C:\", Sanitize(Pane(@"C:\Old\x"), there).Path);
        // with no home to go to, the nearest folder
        Assert.Equal(@"E:\", SessionSanitizer.ReopenFolder(@"E:\x", @"C:\Users\nobody", [], there));
        // the test fixtures' own place for drives
        Assert.Equal(@"C:\Users\me", SessionSanitizer.ReopenFolder(
            @"C:\vol\Stick\x", @"C:\Users\me", [@"C:\vol"], Exists(@"C:\", @"C:\vol", @"C:\Users\me")));
    }

    [Fact]
    public void EachFolderIsAskedAboutOnce()
    {
        var asked = new Dictionary<string, int>();
        SessionSanitizer.Sanitize(Pane(@"C:\a\b", [@"C:\a", @"C:\a\b", @"C:\a", @"C:\a\b"], 3), @"C:\h", [], path =>
        {
            asked[path] = asked.GetValueOrDefault(path) + 1;
            return true;
        });
        Assert.All(asked.Values, count => Assert.Equal(1, count));
    }
}
