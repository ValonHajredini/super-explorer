using System.Diagnostics;

namespace SuperExplorer.Core.Tests;

/// <summary>Which folders get measured, and when (ported from the Mac's FS1 scheduler tests).</summary>
public class FolderSizeSchedulerTests
{
    private static string Folder(string name) => @"C:\fs1\" + name;
    private static List<string> Folders(int n) => Enumerable.Range(0, n).Select(i => Folder($"dir-{i:0000}")).ToList();
    private static FolderTotals Totals(long bytes, int items = 1) => new(items, bytes, bytes);
    private static List<string> Start(FolderSizeScheduler s, double now) => s.Plan(now).Start;

    [Fact]
    public void NothingStartsBeforeTheRowHasBeenWantedForAMoment()
    {
        var s = new FolderSizeScheduler();
        s.SetPane("p", Folders(3), null, 0, 0);
        var early = s.Plan(0.05);
        Assert.Empty(early.Start); // skimming past a row measures nothing
        Assert.Equal(0.15, early.WakeAt); // …but the scheduler asks to be woken when the first one is due
        Assert.Equal(3, Start(s, 0.15).Count);
    }

    [Fact]
    public void AtMostThreeWalksRunAtOnce()
    {
        var s = new FolderSizeScheduler();
        var rows = Folders(10);
        s.SetPane("p", rows, null, 0, 0);
        Assert.Equal(rows.Take(3), Start(s, 1)); // top row first
        Assert.Empty(Start(s, 1.1)); // all three slots are busy
        s.Finished(rows[1], Totals(10), 1.2);
        Assert.Equal([rows[3]], Start(s, 1.2));
        Assert.Equal(3, s.Running.Count);
    }

    [Fact]
    public void ARowThatScrolledAwayIsCancelledAndOneThatScrolledInGoesFirst()
    {
        var s = new FolderSizeScheduler();
        var rows = Folders(20);
        s.SetPane("p", rows[..10], null, 0, 0);
        Assert.Equal(rows[..3], Start(s, 1));
        s.SetPane("p", rows[10..20], null, 0, 2);
        var plan = s.Plan(2);
        Assert.Equal(rows[..3].ToHashSet(), plan.Cancel.ToHashSet()); // nobody sees them any more
        Assert.Empty(plan.Start); // the new rows are still settling
        Assert.Equal(2.15, plan.WakeAt);
        Assert.Equal(rows[10..13], Start(s, 2.15));
    }

    [Fact]
    public void AFolderThatIsWantedAgainWaitsForItsOwnSettleTime()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("p", [a], null, 0, 0);
        Assert.Equal([a], Start(s, 1));
        s.SetPane("p", [], null, 0, 2);
        s.Plan(2); // cancelled
        s.SetPane("p", [a], null, 0, 10);
        Assert.Empty(Start(s, 10.05));
        Assert.Equal([a], Start(s, 10.15));
    }

    [Fact]
    public void TheSelectionComesBeforeTheRowsAndWaitsLonger()
    {
        var s = new FolderSizeScheduler();
        var rows = Folders(5);
        s.SetPane("p", rows, null, 0, 0);
        s.SetSelected("w", [rows[4]], 0);
        Assert.Equal(rows[..3], Start(s, 0.2)); // the selected folder is still settling (0.3 s), the rows are due
        s.Finished(rows[0], Totals(1), 0.3);
        Assert.Equal([rows[4]], Start(s, 0.3)); // once due it goes before the rows that are still waiting
    }

    [Fact]
    public void TheRestOfTheListWaitsForTheRowsAndGoesNearestFirst()
    {
        var s = new FolderSizeScheduler();
        var all = Folders(100);
        s.SetPane("p", all[40..42], all, 40, 0);
        Assert.Empty(Start(s, 0.1)); // no background walk while a visible row still waits for its first walk
        Assert.Equal([all[40], all[41], all[39]], Start(s, 0.15));
        foreach (var i in new[] { 40, 41, 39 }) s.Finished(all[i], Totals(1), 0.2);
        Assert.Equal([all[42], all[38], all[43]], Start(s, 0.2)); // outwards from the visible rows
    }

    [Fact]
    public void AFinishedAnswerIsKeptAndNotMeasuredAgain()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("p", [a], null, 0, 0);
        Assert.Equal([a], Start(s, 1));
        s.Finished(a, Totals(42), 1.5);
        Assert.Equal(42, s.ResultOf(a)?.Bytes);
        Assert.True(s.Plan(2).IsEmpty);
        s.SetPane("p", [], null, 0, 3);
        Assert.Equal(42, s.ResultOf(a)?.Bytes); // still known when nobody wants it: a folder opened again shows it at once
    }

    [Fact]
    public void ACancelledWalkRecordsNothing()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("p", [a], null, 0, 0);
        Start(s, 1);
        Assert.False(s.Finished(a, null, 1.1));
        Assert.Null(s.ResultOf(a));
        Assert.False(s.IsRunning(a));
    }

    [Fact]
    public void AChangedFolderIsMeasuredAgainAfterAQuietMomentAndTheOldAnswerStaysUntilThen()
    {
        var s = new FolderSizeScheduler();
        string parent = Folder("p"), child = Folder(@"p\c"), other = Folder("other");
        s.SetPane("w", [parent, child, other], null, 0, 0);
        Start(s, 1);
        foreach (var path in new[] { parent, child, other }) s.Finished(path, Totals(100), 1);
        s.Invalidate(child, 5);
        Assert.True(s.ResultOf(parent)!.IsStale && s.ResultOf(child)!.IsStale); // the folder and the ones above it
        Assert.False(s.ResultOf(other)!.IsStale);
        Assert.Equal(100, s.ResultOf(child)!.Bytes); // the old size is shown until the new one is in
        Assert.Empty(s.Plan(5.2).Start);
        Assert.Equal(5.5, s.Plan(5.2).WakeAt); // debounced: 0.5 s of quiet
        Assert.Equal(new[] { parent, child }.ToHashSet(), Start(s, 5.5).ToHashSet()); // only the changed folders
    }

    [Fact]
    public void EachChangePushesTheRefreshOutButNotForever()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("w", [a], null, 0, 0);
        Start(s, 1);
        s.Finished(a, Totals(1), 1);
        s.Invalidate(a, 10);
        s.Invalidate(a, 10.4);
        Assert.Equal(10.9, s.ResultOf(a)!.RefreshAt, 6); // a new change restarts the quiet period
        for (var t = 11.0; t <= 60; t += 0.4) s.Invalidate(a, t);
        Assert.True(s.ResultOf(a)!.RefreshAt <= 10 + 30 + 0.001); // a build folder that never rests is measured 30 s after its first change
    }

    [Fact]
    public void AWalkThatWasRunningWhenTheFolderChangedIsFollowedByAnother()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("w", [a], null, 0, 0);
        Start(s, 1);
        s.Invalidate(a, 1); // no result yet: nothing to mark, the running walk is dirty
        s.Finished(a, Totals(5), 1);
        Assert.True(s.ResultOf(a)!.IsStale);
        Assert.Empty(Start(s, 1.4)); // after the quiet moment, not at once
        Assert.Equal([a], Start(s, 1.5));
    }

    [Fact]
    public void AChangedFolderNobodyWantsIsNotWalked()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("w", [a], null, 0, 0);
        Start(s, 1);
        s.Finished(a, Totals(1), 1.1);
        s.SetPane("w", [], null, 0, 2);
        s.Invalidate(a, 3);
        Assert.True(s.Plan(100).IsEmpty);
        s.SetPane("w", [a], null, 0, 200);
        Assert.Empty(Start(s, 200.1)); // a stale answer waits for its settle time too
        Assert.Equal([a], Start(s, 200.2));
    }

    [Fact]
    public void AnAnswerIsTrustedForFiveMinutesThenMeasuredAgain()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("w", [a], null, 0, 0);
        Start(s, 1);
        s.Finished(a, Totals(1), 1.1);
        Assert.True(s.Plan(200).IsEmpty);
        Assert.Equal([a], Start(s, 302));
    }

    [Fact]
    public void ASlowWalkIsRefreshedLessOften()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("w", [a], null, 0, 0);
        Start(s, 1);
        s.Finished(a, Totals(1), 21); // took 20 s
        s.Invalidate(a, 30);
        Assert.Equal(230, s.ResultOf(a)!.RefreshAt, 3); // ten times as long as the walk took
        Assert.Empty(Start(s, 100));
        Assert.Equal([a], Start(s, 230));
    }

    [Fact]
    public void AWindowThatClosesWantsNothing()
    {
        var s = new FolderSizeScheduler();
        string a = Folder("a"), b = Folder("b");
        s.SetSelected("w1", [a], 0);
        s.SetSelected("w2", [b], 0);
        Assert.Equal(new[] { a, b }.ToHashSet(), Start(s, 0.5).ToHashSet());
        s.RemoveOwner("w1", 1);
        var plan = s.Plan(1);
        Assert.Equal([a], plan.Cancel);
        Assert.True(s.IsRunning(b));
    }

    [Fact]
    public void ARunningWalkIsNeverPreemptedByAMoreImportantOne()
    {
        var s = new FolderSizeScheduler();
        var rows = Folders(4);
        s.SetPane("p", rows[..3], null, 0, 0);
        Assert.Equal(rows[..3], Start(s, 1));
        s.SetSelected("w", [rows[3]], 1);
        var plan = s.Plan(2);
        Assert.Empty(plan.Cancel);
        Assert.Empty(plan.Start); // all slots are taken by walks that are still wanted
        Assert.Equal(3, s.Running.Count);
    }

    [Fact]
    public void AFolderTwoPanesShowIsWantedUntilTheLastLetsGo()
    {
        var s = new FolderSizeScheduler();
        var a = Folder("a");
        s.SetPane("p1", [a], null, 0, 0);
        s.SetPane("p2", [a], null, 0, 0);
        Start(s, 1);
        s.RemoveOwner("p1", 2);
        Assert.Empty(s.Plan(2).Cancel);
        s.RemoveOwner("p2", 3);
        Assert.Equal([a], s.Plan(3).Cancel);
    }

    [Fact]
    public void ForgettingAFolderDropsItsDescendants()
    {
        var s = new FolderSizeScheduler();
        string a = Folder("a"), inner = Folder(@"a\inner"), b = Folder("b");
        s.SetPane("w", [a, inner, b], null, 0, 0);
        Start(s, 1);
        foreach (var path in new[] { a, inner, b }) s.Finished(path, Totals(1), 1.1);
        s.Forget(a);
        Assert.Null(s.ResultOf(a));
        Assert.Null(s.ResultOf(inner));
        Assert.NotNull(s.ResultOf(b));
    }

    [Fact]
    public void NearestFirstWalksOutwardsFromTheFocus()
    {
        Assert.Equal([2, 3, 1, 4, 0, 5], FolderSizeScheduler.NearestFirst(6, 2));
        Assert.Equal([0, 1, 2, 3], FolderSizeScheduler.NearestFirst(4, 0));
        Assert.Equal([3, 2, 1, 0], FolderSizeScheduler.NearestFirst(4, 99));
        Assert.Empty(FolderSizeScheduler.NearestFirst(0, 0));
    }

    [Fact]
    public void ABigListIsPlannedWithoutScanningItAgainForEveryAnswer()
    {
        var s = new FolderSizeScheduler();
        s.SetPane("p", [], Folders(20_000), 0, 0);
        var finished = 0;
        var now = 1.0;
        var clock = Stopwatch.StartNew();
        while (finished < 3_000)
        {
            var batch = Start(s, now);
            Assert.NotEmpty(batch);
            foreach (var path in batch) s.Finished(path, Totals(1), now);
            finished += batch.Count;
            now += 0.001;
        }
        Assert.True(clock.Elapsed.TotalSeconds < 5, "the cursor skips what is settled");
    }

    [Fact]
    public void WhatIsBelowAFolderNobodyWatchesAnyMoreIsMeasuredAgainWhenNextWanted()
    {
        var s = new FolderSizeScheduler();
        string a = Folder(@"p\a"), deep = Folder(@"p\kept\b"), away = Folder(@"q\c");
        s.SetPane("w", [a, deep, away], null, 0, 0);
        Start(s, 1);
        foreach (var path in new[] { a, deep, away }) s.Finished(path, Totals(1), 1.1);
        s.SetPane("w", [], null, 0, 2);
        s.Distrust(Folder("p"), [Folder(@"p\kept")]);
        Assert.True(s.ResultOf(a)!.IsStale);
        Assert.False(s.ResultOf(deep)!.IsStale); // still under a watched folder
        Assert.False(s.ResultOf(away)!.IsStale); // outside the folder that was let go
        s.SetPane("w", [a, deep, away], null, 0, 10);
        Assert.Equal([a], Start(s, 10.2));
    }

    [Fact]
    public void AListThatOnlyScrolledIsStillSettledAndAChangeInItIsStillFound()
    {
        var s = new FolderSizeScheduler();
        var all = Folders(50);
        s.SetPane("p", [], all, 0, 0);
        var now = 1.0;
        while (true)
        {
            var batch = Start(s, now);
            if (batch.Count == 0) break;
            foreach (var path in batch) s.Finished(path, Totals(1), now);
            now += 0.001;
        }
        s.SetPane("p", all[20..25], all, 20, now);
        Assert.True(s.Plan(now + 1).IsEmpty);
        s.Invalidate(all[40], now + 1);
        Assert.Equal([all[40]], Start(s, now + 5));
    }

    [Fact]
    public void AListTooBigForTheMemoryOfAnswersKeepsThemAllWhileItIsWanted()
    {
        var s = new FolderSizeScheduler(new FolderSizeScheduler.Options { MaxResults = 100 });
        var all = Folders(400);
        s.SetPane("p", [], all, 0, 0);
        var now = 1.0;
        while (true)
        {
            var batch = Start(s, now);
            if (batch.Count == 0) break;
            foreach (var path in batch) s.Finished(path, Totals(1), now);
            now += 0.001;
        }
        Assert.Equal(400, s.Results.Count); // what is wanted is never dropped (and never walked twice)
        s.RemoveOwner("p", now);
        s.SetPane("p", [Folder("z")], null, 0, now);
        Start(s, now + 1);
        s.Finished(Folder("z"), Totals(1), now + 2);
        Assert.True(s.Results.Count <= 401);
    }

    [Fact]
    public void ScrollingAndSelectingInAHugeSortedListStaysCheap()
    {
        var s = new FolderSizeScheduler();
        var all = Folders(100_000);
        s.SetPane("p", all[..40], all, 0, 0);
        s.Plan(1);
        var clock = Stopwatch.StartNew();
        for (var i = 1; i <= 50; i++)
        {
            var at = 1 + i / 100.0;
            s.SetPane("p", all[i..(i + 40)], all, i, at);
            s.SetSelected("w", [all[i]], at);
            s.Plan(at);
        }
        Assert.True(clock.Elapsed.TotalMilliseconds / 50 < 100, "no set of 100,000 folders is rebuilt per scroll or arrow key");
    }
}
