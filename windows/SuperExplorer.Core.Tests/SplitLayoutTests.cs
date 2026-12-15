namespace SuperExplorer.Core.Tests;

public class SplitLayoutTests
{
    /// <summary>A tab with <paramref name="count"/> panes, each in its own folder (C:\p0, C:\p1…), the pane at <paramref name="active"/> active.</summary>
    private static TabState Tab(TabLayout layout, int count, int active = 0)
    {
        var panes = Enumerable.Range(0, count).Select(i => new PaneState($@"C:\p{i}")).ToList();
        return new TabState(panes, panes[active].Id, layout: layout);
    }

    private static List<string> Paths(TabState tab) => tab.Panes.Select(p => p.Path).ToList();
    private static List<PaneId> Ids(int n) => Enumerable.Range(0, n).Select(_ => PaneId.New()).ToList();

    // MARK: layouts

    [Fact]
    public void EachLayoutShowsItsPanes() => Assert.Equal([1, 2, 2, 4], TabLayouts.All.Select(l => l.PaneCount()));

    [Fact]
    public void ALayoutThatDoesNotFitItsPanesBecomesOneThatDoes()
    {
        Assert.Equal(TabLayout.Single, TabLayouts.Fitting(1, TabLayout.Quad));
        Assert.Equal(TabLayout.Down, TabLayouts.Fitting(2, TabLayout.Down));
        Assert.Equal(TabLayout.Right, TabLayouts.Fitting(2, TabLayout.Right));
        Assert.Equal(TabLayout.Right, TabLayouts.Fitting(2, TabLayout.Single));
        Assert.Equal(TabLayout.Right, TabLayouts.Fitting(2, TabLayout.Quad));
        Assert.Equal(TabLayout.Quad, TabLayouts.Fitting(3, TabLayout.Right));
        Assert.Equal(TabLayout.Quad, TabLayouts.Fitting(4, TabLayout.Single));
    }

    [Fact]
    public void DividerSharesAreSane()
    {
        Assert.Equal(new SplitSizes(0.5, 0.5), SplitSizes.Equal);
        Assert.Equal(0.3, new SplitSizes(0.3, 0.7).Col);
        // outside the open range, or not a number: the middle, never a pane of no width
        foreach (var bad in new[] { 0.0, 1.0, -0.2, 1.7, double.NaN, double.PositiveInfinity })
            Assert.Equal(SplitSizes.Equal, new SplitSizes(bad, bad));
    }

    [Fact]
    public void LayoutNamesRoundTripAndUnknownOnesAreSingle()
    {
        foreach (var layout in TabLayouts.All) Assert.Equal(layout, TabLayouts.Parse(layout.Name()));
        Assert.Equal(TabLayout.Single, TabLayouts.Parse("hexagon"));
        Assert.Equal(TabLayout.Single, TabLayouts.Parse(null));
    }

    // MARK: where the panes lie

    [Fact]
    public void EachLayoutIsAGrid()
    {
        var ids = Ids(4);
        Assert.Equal([[ids[0]]], new SplitShape(TabLayout.Single, [ids[0]]).Rows);
        Assert.Equal([[ids[0], ids[1]]], new SplitShape(TabLayout.Right, ids.Take(2)).Rows);
        Assert.Equal([[ids[0]], [ids[1]]], new SplitShape(TabLayout.Down, ids.Take(2)).Rows);
        Assert.Equal([[ids[0], ids[1]], [ids[2], ids[3]]], new SplitShape(TabLayout.Quad, ids).Rows);
    }

    [Fact]
    public void AGridOfThreeHasTwoOnTopAndOneSpanningTheBottom()
    {
        var ids = Ids(3);
        var shape = new SplitShape(TabLayout.Quad, ids);
        Assert.Equal([[ids[0], ids[1]], [ids[2]]], shape.Rows);
        Assert.True(shape.HasColumnDivider && shape.HasRowDivider);
    }

    [Fact]
    public void WhichDividersALayoutHas()
    {
        var ids = Ids(4);
        var single = new SplitShape(TabLayout.Single, [ids[0]]);
        Assert.False(single.HasColumnDivider || single.HasRowDivider);
        var right = new SplitShape(TabLayout.Right, ids.Take(2));
        Assert.True(right.HasColumnDivider);
        Assert.False(right.HasRowDivider);
        var down = new SplitShape(TabLayout.Down, ids.Take(2));
        Assert.False(down.HasColumnDivider);
        Assert.True(down.HasRowDivider);
        var quad = new SplitShape(TabLayout.Quad, ids);
        Assert.True(quad.HasColumnDivider && quad.HasRowDivider && quad.ColumnCount == 2 && quad.RowCount == 2);
    }

    [Fact]
    public void ALayoutThatDisagreesWithItsPanesIsDrawnForThePanesThereAre()
    {
        var ids = Ids(4);
        Assert.Equal([[ids[0]]], new SplitShape(TabLayout.Quad, [ids[0]]).Rows);
        Assert.Equal([[ids[0], ids[1]]], new SplitShape(TabLayout.Quad, ids.Take(2)).Rows);
        Assert.Equal([[ids[0], ids[1]]], new SplitShape(TabLayout.Single, ids.Take(2)).Rows);
        Assert.Equal([[ids[0]], [ids[1]]], new SplitShape(TabLayout.Down, ids).Rows);
        Assert.Equal(ids, new SplitShape(TabLayout.Quad, ids.Append(PaneId.New())).Ids);
        Assert.Empty(new SplitShape(TabLayout.Single, []).Rows);
    }

    [Fact]
    public void NextAndPreviousWrapAround()
    {
        var ids = Ids(4);
        var q = new SplitShape(TabLayout.Quad, ids);
        Assert.Equal(ids[1], q.Next(ids[0]));
        Assert.Equal(ids[0], q.Next(ids[3]));
        Assert.Equal(ids[0], q.Previous(ids[1]));
        Assert.Equal(ids[3], q.Previous(ids[0]));
        var one = new SplitShape(TabLayout.Single, [ids[0]]);
        Assert.Null(one.Next(ids[0]));
        Assert.Null(one.Previous(ids[0]));
        Assert.Null(q.Next(PaneId.New()));
    }

    // MARK: changing the layout

    [Fact]
    public void ANewPaneCopiesTheActivePane()
    {
        var t = Tab(TabLayout.Single, 1);
        t.Panes[0].Navigate(@"C:\p0\inner");
        t.Panes[0].Navigate(@"C:\p0\inner\deep", [@"C:\p0\inner\deep\a.txt"]);
        t.Panes[0].ViewMode = "icon";
        t.Panes[0].Sort = new SortSpec(SortKey.Size, false);
        t.Panes[0].ShowHidden = true;
        var change = t.SetLayout(TabLayout.Right);
        Assert.Equal(TabLayout.Right, t.Layout);
        Assert.Equal(2, t.Panes.Count);
        Assert.Equal([t.Panes[1].Id], change.Added);
        Assert.Empty(change.Removed);
        var copy = t.Panes[1];
        Assert.Equal(@"C:\p0\inner\deep", copy.Path);
        Assert.Equal("icon", copy.ViewMode);
        Assert.True(copy.ShowHidden);
        Assert.Equal(new SortSpec(SortKey.Size, false), copy.Sort);
        // its own life: no history, no selection
        Assert.Equal([@"C:\p0\inner\deep"], copy.History);
        Assert.False(copy.CanGoBack);
        Assert.Empty(copy.Selection);
        Assert.Null(copy.Search);
        Assert.NotEqual(t.Panes[0].Id, copy.Id);
        Assert.Equal(t.Panes[0].Id, t.ActivePaneId); // splitting does not move the keyboard
    }

    [Fact]
    public void ANewPaneCopiesTheActivePaneNotTheFirstOne()
    {
        var t = Tab(TabLayout.Right, 2, active: 1);
        t.Panes[1].ViewMode = "icon";
        t.SetLayout(TabLayout.Quad);
        Assert.Equal([@"C:\p0", @"C:\p1", @"C:\p1", @"C:\p1"], Paths(t));
        Assert.Equal("icon", t.Panes[2].ViewMode);
        Assert.Equal("icon", t.Panes[3].ViewMode);
    }

    [Fact]
    public void GoingToFourPanesAddsThreeFromSingleAndTwoFromASplit()
    {
        var t = Tab(TabLayout.Single, 1);
        Assert.Equal(3, t.SetLayout(TabLayout.Quad).Added.Count);
        Assert.Equal(4, t.Panes.Count);
        var s = Tab(TabLayout.Down, 2);
        Assert.Equal(2, s.SetLayout(TabLayout.Quad).Added.Count);
        Assert.Equal(4, s.Panes.Count);
    }

    [Fact]
    public void RightAndDownKeepTheSamePanes()
    {
        var t = Tab(TabLayout.Right, 2, active: 1);
        var ids = t.Panes.Select(p => p.Id).ToList();
        var change = t.SetLayout(TabLayout.Down);
        Assert.True(change.IsEmpty);
        Assert.Equal(TabLayout.Down, t.Layout);
        Assert.Equal(ids, t.Panes.Select(p => p.Id));
        Assert.Equal(ids[1], t.ActivePaneId);
    }

    [Fact]
    public void AGridOfThreePanesGrowsBackToFour()
    {
        var t = Tab(TabLayout.Quad, 4);
        t.ClosePane(t.Panes[3].Id);
        Assert.Equal(TabLayout.Quad, t.Layout);
        Assert.Equal(3, t.Panes.Count);
        Assert.Single(t.SetLayout(TabLayout.Quad).Added);
        Assert.Equal(4, t.Panes.Count);
    }

    [Fact]
    public void GoingBackToSingleKeepsTheActivePane()
    {
        var t = Tab(TabLayout.Quad, 4, active: 2);
        var keep = t.Panes[2].Id;
        var change = t.SetLayout(TabLayout.Single);
        Assert.Equal(TabLayout.Single, t.Layout);
        Assert.Equal([keep], t.Panes.Select(p => p.Id));
        Assert.Equal(keep, t.ActivePaneId);
        Assert.Equal(3, change.Removed.Count);
        Assert.Empty(change.Added);
    }

    [Fact]
    public void ShrinkingKeepsTheActivePaneAndTheEarliestOthersInOrder()
    {
        var t = Tab(TabLayout.Quad, 4, active: 3);
        t.SetLayout(TabLayout.Right);
        Assert.Equal([@"C:\p0", @"C:\p3"], Paths(t));
        Assert.Equal(t.Panes[1].Id, t.ActivePaneId);
        var u = Tab(TabLayout.Quad, 4, active: 1);
        u.SetLayout(TabLayout.Down);
        Assert.Equal([@"C:\p0", @"C:\p1"], Paths(u));
        var v = Tab(TabLayout.Quad, 4, active: 0);
        v.SetLayout(TabLayout.Right);
        Assert.Equal([@"C:\p0", @"C:\p1"], Paths(v));
    }

    [Fact]
    public void KeptPanesIsTheSameRuleForAnyoneWhoNeedsToKnowBeforehand()
    {
        var ids = Ids(4);
        Assert.Equal([ids[0], ids[2]], TabState.KeptPanes(ids, ids[2], 2));
        Assert.Equal([ids[0]], TabState.KeptPanes(ids, ids[0], 1));
        Assert.Equal(ids, TabState.KeptPanes(ids, ids[3], 4));
    }

    [Fact]
    public void TheSameLayoutAgainChangesNothing()
    {
        var t = Tab(TabLayout.Quad, 4, active: 1);
        var before = t.Panes.Select(p => p.Id).ToList();
        Assert.True(t.SetLayout(TabLayout.Quad).IsEmpty);
        Assert.Equal(before, t.Panes.Select(p => p.Id));
        Assert.Equal(before[1], t.ActivePaneId);
    }

    [Fact]
    public void SwitchingThroughEveryLayoutNeverLosesTheActivePane()
    {
        var t = Tab(TabLayout.Single, 1);
        var first = t.ActivePaneId;
        foreach (var layout in new[] { TabLayout.Quad, TabLayout.Right, TabLayout.Down, TabLayout.Quad, TabLayout.Single, TabLayout.Down, TabLayout.Single })
        {
            t.SetLayout(layout);
            Assert.Equal(layout.PaneCount(), t.Panes.Count);
            Assert.Contains(t.Panes, p => p.Id == t.ActivePaneId);
        }
        Assert.Equal(first, t.ActivePaneId);
    }

    // MARK: closing

    [Fact]
    public void ClosingOneOfTwoMakesItSingle()
    {
        var t = Tab(TabLayout.Right, 2);
        var (gone, other) = (t.Panes[0].Id, t.Panes[1].Id);
        var change = t.ClosePane(gone);
        Assert.Equal([gone], change!.Removed);
        Assert.Empty(change.Added);
        Assert.Equal(TabLayout.Single, t.Layout);
        Assert.Equal([other], t.Panes.Select(p => p.Id));
        Assert.Equal(other, t.ActivePaneId);
    }

    [Fact]
    public void TheLastPaneIsNeverClosed()
    {
        var t = Tab(TabLayout.Single, 1);
        Assert.Null(t.ClosePane(t.Panes[0].Id));
        Assert.Single(t.Panes);
    }

    [Fact]
    public void APaneThatIsNotInTheTabIsNotClosed()
    {
        var t = Tab(TabLayout.Right, 2);
        Assert.Null(t.ClosePane(PaneId.New()));
        Assert.Equal(2, t.Panes.Count);
    }

    [Fact]
    public void AGridOfFourKeepsItsGridWithThreePanes()
    {
        for (var index = 0; index < 4; index++)
        {
            var t = Tab(TabLayout.Quad, 4);
            t.ClosePane(t.Panes[index].Id);
            Assert.Equal(TabLayout.Quad, t.Layout);
            Assert.Equal(3, t.Panes.Count);
        }
    }

    [Fact]
    public void AGridOfThreeBecomesASplitRightWhenTheSpanningPaneGoes()
    {
        var t = Tab(TabLayout.Quad, 4);
        t.ClosePane(t.Panes[3].Id); // two on top, [2] spanning the bottom
        t.ClosePane(t.Panes[2].Id); // the one that spanned the bottom is gone
        Assert.Equal(TabLayout.Right, t.Layout);
        Assert.Equal([@"C:\p0", @"C:\p1"], Paths(t));
    }

    [Fact]
    public void AGridOfThreeBecomesASplitDownWhenATopPaneGoes()
    {
        for (var gone = 0; gone < 2; gone++)
        {
            var t = Tab(TabLayout.Quad, 4);
            t.ClosePane(t.Panes[3].Id);
            var survivors = t.Panes.Select(p => p.Id).Where((_, i) => i != gone).ToList();
            t.ClosePane(t.Panes[gone].Id);
            Assert.Equal(TabLayout.Down, t.Layout);
            Assert.Equal(survivors, t.Panes.Select(p => p.Id));
        }
    }

    [Fact]
    public void ClosingTheActivePaneActivatesTheOneBeforeIt()
    {
        var t = Tab(TabLayout.Quad, 4, active: 2);
        var before = t.Panes[1].Id;
        t.ClosePane(t.Panes[2].Id);
        Assert.Equal(before, t.ActivePaneId);
    }

    [Fact]
    public void ClosingTheFirstActivePaneActivatesTheNewFirst()
    {
        var t = Tab(TabLayout.Right, 2, active: 0);
        var second = t.Panes[1].Id;
        t.ClosePane(t.Panes[0].Id);
        Assert.Equal(second, t.ActivePaneId);
    }

    [Fact]
    public void ClosingAnotherPaneKeepsTheActiveOne()
    {
        var t = Tab(TabLayout.Quad, 4, active: 3);
        var active = t.ActivePaneId;
        t.ClosePane(t.Panes[0].Id);
        Assert.Equal(active, t.ActivePaneId);
    }

    [Fact]
    public void TheSplitSizesSurviveAClose()
    {
        var t = Tab(TabLayout.Right, 2);
        t.Split = new SplitSizes(0.3, 0.5);
        t.ClosePane(t.Panes[1].Id);
        Assert.Equal(new SplitSizes(0.3, 0.5), t.Split);
    }

    // MARK: the browser state

    [Fact]
    public void TheActiveTabIsSplitAndItsDividersRemembered()
    {
        var state = new BrowserState(@"C:\a");
        var change = state.SetLayout(TabLayout.Quad);
        Assert.Equal(3, change.Added.Count);
        Assert.Equal(TabLayout.Quad, state.ActiveTab.Layout);
        Assert.Equal(4, state.ActiveTab.Panes.Count);
        state.SetSplitSizes(new SplitSizes(0.7, 0.4));
        Assert.Equal(new SplitSizes(0.7, 0.4), state.ActiveTab.Split);
        var gone = state.ActiveTab.Panes[3].Id;
        Assert.Equal([gone], state.ClosePane(gone)!.Removed);
        Assert.Null(state.Pane(gone));
    }

    [Fact]
    public void EachPaneNavigatesOnItsOwn()
    {
        var state = new BrowserState(@"C:\a");
        state.SetLayout(TabLayout.Right);
        var (p0, p1) = (state.ActiveTab.Panes[0].Id, state.ActiveTab.Panes[1].Id);
        state.Navigate(p1, @"C:\b");
        state.Navigate(p1, @"C:\b\c");
        Assert.Equal(@"C:\a", state.Pane(p0)!.Path);
        Assert.Equal(@"C:\b\c", state.Pane(p1)!.Path);
        state.GoBack(p1);
        Assert.Equal(@"C:\b", state.Pane(p1)!.Path);
        Assert.Equal([@"C:\a"], state.Pane(p0)!.History);
    }

    [Fact]
    public void ClosingAPaneOfAnUnknownIdChangesNothing()
    {
        var state = new BrowserState(@"C:\a");
        state.SetLayout(TabLayout.Right);
        Assert.Null(state.ClosePane(PaneId.New()));
        Assert.Equal(2, state.ActiveTab.Panes.Count);
    }

    [Fact]
    public void ActivatingThePaneThatIsActiveIsNoChange()
    {
        var state = new BrowserState(@"C:\a");
        state.SetLayout(TabLayout.Right);
        var (p0, p1) = (state.ActiveTab.Panes[0].Id, state.ActiveTab.Panes[1].Id);
        Assert.False(state.ActivatePane(p0));
        Assert.True(state.ActivatePane(p1));
        Assert.Equal(p1, state.ActivePane.Id);
    }

    // MARK: the session

    [Fact]
    public void TheLayoutTheDividersAndTheActivePaneComeBack()
    {
        var state = new BrowserState(@"C:\p0");
        state.SetLayout(TabLayout.Quad);
        state.ActiveTab.Split = new SplitSizes(0.35, 0.62);
        state.ActivatePane(state.ActiveTab.Panes[2].Id);
        var saved = state.SessionSnapshot();
        Assert.Equal("quad", saved.Layout);
        Assert.Equal(2, saved.ActivePane);
        Assert.Equal((0.35, 0.62), (saved.SplitCol, saved.SplitRow));
        var restored = BrowserState.Restore(saved)!;
        Assert.Equal(TabLayout.Quad, restored.ActiveTab.Layout);
        Assert.Equal(4, restored.ActiveTab.Panes.Count);
        Assert.Equal(new SplitSizes(0.35, 0.62), restored.ActiveTab.Split);
        Assert.Equal(restored.ActiveTab.Panes[2].Id, restored.ActiveTab.ActivePaneId);
    }

    [Fact]
    public void ASplitDownComesBackAsOneThroughJson()
    {
        var state = new BrowserState(@"C:\a");
        state.SetLayout(TabLayout.Down);
        state.SetSplitSizes(new SplitSizes(0.5, 0.25));
        var json = new SessionSnapshot([new SessionWindow(new WindowFrame(0, 0, 900, 600), false, 0, [state.SessionSnapshot()])]).ToJson();
        var tab = SessionSnapshot.FromJson(json)!.Windows[0].Tabs[0];
        var restored = BrowserState.Restore(tab)!;
        Assert.Equal(TabLayout.Down, restored.ActiveTab.Layout);
        Assert.Equal(0.25, restored.ActiveTab.Split.Row);
    }

    [Fact]
    public void AFileFromBeforeSplitsHasNoDividersAndOneSinglePane()
    {
        const string old = """{"version":1,"windows":[{"frame":{"x":0,"y":0,"width":900,"height":600},"isMaximized":false,"selectedTab":0,"tabs":[{"layout":"single","activePane":0,"panes":[{"path":"C:\\a"}]}]}]}""";
        var tab = SessionSnapshot.FromJson(old)!.Windows[0].Tabs[0];
        Assert.Equal(0.5, tab.SplitCol);
        Assert.Equal(0.5, tab.SplitRow);
        Assert.Equal(TabLayout.Single, BrowserState.Restore(tab)!.ActiveTab.Layout);
    }

    private static SessionPane Saved(string path) =>
        new(path, [path], 0, [], null, "list", SortSpec.Default, false);

    [Fact]
    public void ALayoutThatDoesNotMatchItsPanesIsMended()
    {
        Assert.Equal(TabLayout.Single, BrowserState.Restore(new SessionTab("quad", 0, [Saved(@"C:\a")]))!.ActiveTab.Layout);
        Assert.Equal(TabLayout.Right, BrowserState.Restore(new SessionTab("single", 0, [Saved(@"C:\a"), Saved(@"C:\b")]))!.ActiveTab.Layout);
        Assert.Equal(TabLayout.Quad, BrowserState.Restore(new SessionTab("right", 0, Enumerable.Range(0, 3).Select(i => Saved($@"C:\{i}")).ToList()))!.ActiveTab.Layout);
        Assert.Equal(TabLayout.Right, BrowserState.Restore(new SessionTab("hexagon", 0, [Saved(@"C:\a"), Saved(@"C:\b")]))!.ActiveTab.Layout);
    }

    [Fact]
    public void MoreThanFourPanesAreCappedAtFour()
    {
        var many = new SessionTab("quad", 6, Enumerable.Range(0, 9).Select(i => Saved($@"C:\{i}")).ToList());
        var restored = BrowserState.Restore(many)!;
        Assert.Equal(4, restored.ActiveTab.Panes.Count);
        Assert.Equal(TabLayout.Quad, restored.ActiveTab.Layout);
        Assert.Equal(restored.ActiveTab.Panes[0].Id, restored.ActiveTab.ActivePaneId); // pane 6 is not there any more
    }

    // MARK: the dividers

    [Fact]
    public void APaneKeepsItsMinimum()
    {
        var (lo, hi) = SplitRatio.Bounds(1000, 240);
        Assert.Equal((0.24, 0.76), (lo, hi));
        Assert.Equal(0.24, SplitRatio.Clamp(0.1, 1000, 240));
        Assert.Equal(0.76, SplitRatio.Clamp(0.95, 1000, 240));
        Assert.Equal(0.5, SplitRatio.Clamp(0.5, 1000, 240));
    }

    [Fact]
    public void BoundsRoundInwardsSoBothPanesKeepTheirMinimum()
    {
        const double available = 777;
        var (lo, hi) = SplitRatio.Bounds(available, 240);
        Assert.True(lo * available >= 240);
        Assert.True((1 - hi) * available >= 240);
    }

    [Fact]
    public void TooLittleRoomForTwoMinimumPanesIsTheMiddle()
    {
        Assert.Equal((0.5, 0.5), SplitRatio.Bounds(400, 240));
        Assert.Equal(0.5, SplitRatio.Clamp(0.9, 479, 240));
        Assert.Equal((0.5, 0.5), SplitRatio.Bounds(480, 240));
    }

    [Fact]
    public void DraggingMovesByTheShareOfThePixels()
    {
        Assert.Equal(0.6, SplitRatio.Dragged(0.5, 100, 1000, 240));
        Assert.Equal(0.24, SplitRatio.Dragged(0.5, -900, 1000, 240));
        Assert.Equal(0.5, SplitRatio.Dragged(0.5, 50, 0, 240));
    }

    [Fact]
    public void AKeyMovesTwoPercentAndHomeEndGoToTheEnds()
    {
        Assert.Equal(0.52, SplitRatio.Stepped(0.5, SplitRatio.Step.More, 1000, 240));
        Assert.Equal(0.48, SplitRatio.Stepped(0.5, SplitRatio.Step.Less, 1000, 240));
        Assert.Equal(0.76, SplitRatio.Stepped(0.75, SplitRatio.Step.More, 1000, 240)); // stops at the limit
        Assert.Equal(0.24, SplitRatio.Stepped(0.5, SplitRatio.Step.Smallest, 1000, 240));
        Assert.Equal(0.76, SplitRatio.Stepped(0.5, SplitRatio.Step.Largest, 1000, 240));
        Assert.Equal(50, SplitRatio.Percent(0.5));
        Assert.Equal(24, SplitRatio.Percent(0.2449));
    }

    [Fact]
    public void TheWindowNeedsRoomForEveryColumnAndRow()
    {
        var ids = Ids(4);
        Assert.Equal((481.0, 321.0), SplitMetrics.MinimumSize(new SplitShape(TabLayout.Quad, ids), 1));
        Assert.Equal((481.0, 160.0), SplitMetrics.MinimumSize(new SplitShape(TabLayout.Right, ids.Take(2)), 1));
        Assert.Equal((240.0, 160.0), SplitMetrics.MinimumSize(new SplitShape(TabLayout.Single, [ids[0]]), 1));
    }

    // MARK: the model

    private sealed class Lister : IDirectoryLister
    {
        public Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default) =>
            Task.FromResult(new DirectoryListing(folder, []));
    }

    [Fact]
    public async Task TheModelListsNewPanesAndTellsWhoWentAndWhoIsActive()
    {
        var model = new BrowserModel(new BrowserState(@"C:"), new Lister());
        var layouts = 0;
        var active = new List<PaneId>();
        model.LayoutChanged += () => layouts++;
        model.ActivePaneChanged += active.Add;
        await model.SetLayoutAsync(TabLayout.Right);
        Assert.Equal(1, layouts);
        var (first, second) = (model.ActiveTab.Panes[0].Id, model.ActiveTab.Panes[1].Id);
        Assert.Equal(LoadState.Loaded, model.Entries(second).State);
        Assert.True(model.ActivatePane(second));
        Assert.False(model.ActivatePane(second)); // already there: no announcement
        Assert.Equal([second], active);
        Assert.Equal(second, model.ActivePane.Id);
        Assert.True(model.ClosePane(second)); // the active one: the one before it takes over
        Assert.Equal([second, first], active);
        Assert.Equal(TabLayout.Single, model.Layout);
        Assert.False(model.ClosePane(first)); // the last pane stays
    }
}
