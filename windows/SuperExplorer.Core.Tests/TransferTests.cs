using System.Globalization;

namespace SuperExplorer.Core.Tests;

public class TransferLanesTests
{
    private static string AsIs(string path) => path;

    [Fact]
    public void OverlapIsTheSameInsideOrAroundNeverJustASharedStart()
    {
        Assert.True(TransferLanes.Overlap([@"C:\a\b"], [@"C:\A\B"]));
        Assert.True(TransferLanes.Overlap([@"C:\a\b"], [@"C:\a\b\c"]));
        Assert.True(TransferLanes.Overlap([@"C:\a\b\c"], [@"C:\a\b"]));
        Assert.False(TransferLanes.Overlap([@"C:\a\b"], [@"C:\a\bc"]));
        Assert.True(TransferLanes.Overlap([@"C:\x", @"C:\a\b"], [@"C:\q", @"C:\a\b\c"]));
        Assert.True(TransferLanes.Overlap([@"C:\"], [@"C:\anything"]));
    }

    [Fact]
    public void KeysAreTheDestinationAndEachSourceThroughItsResolvedFolder()
    {
        var keys = TransferLanes.Keys([@"C:\Link\a.txt", @"C:\Link\b.txt"], @"C:\Dst", p => p == @"C:\Link" ? @"C:\Real" : p);
        Assert.Equal([@"C:\Dst", @"C:\Real\a.txt", @"C:\Real\b.txt"], keys.Order());

        var many = Enumerable.Range(0, 40).Select(i => $@"C:\Src\f{i}.txt").ToList();
        keys = TransferLanes.Keys(many, @"C:\Dst", AsIs);
        Assert.Equal([@"C:\Dst", @"C:\Src"], keys.Order()); // a huge selection is its folder
    }

    [Fact]
    public async Task ThoseThatShareNoFolderRunSideBySide()
    {
        var lanes = new TransferLanes();
        var a = lanes.Enter([@"C:\one\a", @"C:\one\dst"]);
        var b = lanes.Enter([@"C:\two\b", @"C:\two\dst"]);
        Assert.False(a.IsWaiting || b.IsWaiting);
        await lanes.ReadyAsync(b).WaitAsync(TimeSpan.FromSeconds(2)); // while a still runs
        lanes.Release(a);
        lanes.Release(b);
        Assert.Equal(0, lanes.Count);
    }

    [Fact]
    public async Task TheSameFoldersTakeTurnsInTheOrderOfTheCalls()
    {
        var lanes = new TransferLanes();
        var one = lanes.Enter([@"C:\d"]);
        var two = lanes.Enter([@"C:\d"]);
        var three = lanes.Enter([@"C:\d"]);
        Assert.False(one.IsWaiting);
        Assert.True(two.IsWaiting && three.IsWaiting);
        var second = lanes.ReadyAsync(two);
        var third = lanes.ReadyAsync(three);
        Assert.False(second.IsCompleted);
        lanes.Release(one);
        await second.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.False(third.IsCompleted); // behind the second too, not only the first
        lanes.Release(two);
        await third.WaitAsync(TimeSpan.FromSeconds(2));
        lanes.Release(three);
        lanes.Release(three); // twice is harmless
        Assert.Equal(0, lanes.Count);
    }

    [Fact]
    public async Task CancelEndsTheWaitButKeepsThePlaceUntilItLeaves()
    {
        var lanes = new TransferLanes();
        var first = lanes.Enter([@"C:\d"]);
        var second = lanes.Enter([@"C:\d"]);
        var third = lanes.Enter([@"C:\d"]);
        using var cancel = new CancellationTokenSource();
        var secondWaits = lanes.ReadyAsync(second, cancel.Token);
        var thirdWaits = lanes.ReadyAsync(third);
        cancel.Cancel();
        await secondWaits.WaitAsync(TimeSpan.FromSeconds(2));
        Assert.False(thirdWaits.IsCompleted);
        lanes.Release(second);
        lanes.Release(first);
        await thirdWaits.WaitAsync(TimeSpan.FromSeconds(2));
    }

    [Fact]
    public async Task ArrivalsKeepTheOrderOfTheCallsAlthoughPathsAreResolvedLater()
    {
        var lanes = new TransferLanes();
        var slow = lanes.ArriveAsync([@"C:\s\a"], @"C:\d", p => { Thread.Sleep(50); return p; });
        var quick = lanes.ArriveAsync([@"C:\s\b"], @"C:\d", AsIs);
        var (first, second) = (await slow, await quick);
        Assert.True(first.Id < second.Id);
        Assert.False(first.IsWaiting);
        Assert.True(second.IsWaiting);
    }
}

public class TransferTextTests
{
    private static readonly CultureInfo English = CultureInfo.GetCultureInfo("en-US");

    [Fact]
    public void TheTitleNamesTheVerbTheItemsAndTheDestination()
    {
        Assert.Equal("Copying 3 items to “Downloads”", TransferText.Title(TransferKind.Copy, 3, "Downloads", English));
        Assert.Equal("Moving 1 item to “Documents”", TransferText.Title(TransferKind.Move, 1, "Documents", English));
        Assert.Equal("Duplicating 2 items", TransferText.Title(TransferKind.Duplicate, 2, "ignored", English));
    }

    [Fact]
    public void TheFractionIsKnownOnlyWhenTheTotalIsAndHonest()
    {
        Assert.Equal(0.25, TransferText.Fraction(new TransferSnapshot(BytesDone: 50, BytesTotal: 200)));
        Assert.Null(TransferText.Fraction(new TransferSnapshot(BytesDone: 50)));
        Assert.Null(TransferText.Fraction(new TransferSnapshot(BytesDone: 300, BytesTotal: 200)));
        Assert.Equal(0.25, TransferText.Fraction(new TransferSnapshot(ItemsDone: 1, ItemsTotal: 4)));
    }

    [Fact]
    public void TheTimeLeftIsRoundedTheWayPeopleSayIt()
    {
        Assert.Equal("a few seconds left", TransferText.TimeLeft(4));
        Assert.Equal("about 35 sec left", TransferText.TimeLeft(33));
        Assert.Equal("about 2 min left", TransferText.TimeLeft(119));
        Assert.Equal("about 2 hr left", TransferText.TimeLeft(7200));
    }

    [Fact]
    public void TheLineSaysWhatIsDoneWhatIsToDoAndWhenItEnds()
    {
        var running = new TransferSnapshot(BytesDone: 1L << 30, BytesTotal: 4L << 30);
        Assert.Equal("1.00 GB of 4.00 GB — about 2 min left",
            TransferText.ProgressLine(running, TransferKind.Copy, "about 2 min left", English));
        Assert.Equal("1.00 GB of 4.00 GB", TransferText.ProgressLine(running, TransferKind.Copy, null, English));
        Assert.Equal("Preparing…", TransferText.ProgressLine(new TransferSnapshot(), TransferKind.Copy, null, English));
        var untotalled = new TransferSnapshot(BytesDone: 3 << 20);
        Assert.Equal("3.00 MB copied", TransferText.ProgressLine(untotalled, TransferKind.Copy, null, English));
        Assert.Equal("3.00 MB moved", TransferText.ProgressLine(untotalled, TransferKind.Move, null, English));
        Assert.Equal(TransferText.Waiting,
            TransferText.ProgressLine(new TransferSnapshot(IsWaiting: true), TransferKind.Copy, null, English));
        Assert.Equal("0 KB", TransferText.Size(0, English));
        Assert.Equal("512 KB", TransferText.Size(512 * 1024, English));
    }

    [Fact]
    public void TheRateIsSmoothedAndNeedsTwoLooks()
    {
        var rate = new TransferRate();
        rate.Add(0, 0);
        Assert.Null(rate.SecondsLeft(1000));
        rate.Add(100_000_000, 1);
        Assert.Equal(100_000_000, rate.BytesPerSecond, 0);
        rate.Add(100_000_000, 2); // a stall pulls the estimate down gradually
        Assert.InRange(rate.BytesPerSecond, 1, 99_999_999);
        Assert.Null(rate.SecondsLeft(0));
    }
}

public class TransferTrackerTests
{
    [Fact]
    public void TwoRunsOfTheEngineAddUp()
    {
        var tracker = new TransferTracker();
        tracker.BeginRun();
        Assert.Equal(100, tracker.Report(100, 100, 1, 1));
        tracker.BeginRun();
        Assert.Equal(20, tracker.Report(20, 50, 0, 1));
        var now = tracker.Snapshot;
        Assert.Equal((120L, 150L, 1L, 2L), (now.BytesDone, now.BytesTotal!.Value, now.ItemsDone, now.ItemsTotal!.Value));
    }

    [Fact]
    public void WhatStaysCutAfterACancelledMoveIsWhatWasNeitherDoneNorRefused()
    {
        Assert.Equal([@"C:\w\d", @"C:\w\e"], TransferPlan.UnfinishedSources(
            [@"C:\w\a", @"C:\w\b", @"C:\w\d", @"C:\w\e", @"C:\w\D"], done: [@"C:\w\a"], failed: [@"C:\w\b"]));
        Assert.Empty(TransferPlan.UnfinishedSources([@"C:\w\a"], [@"C:\w\a"], []));
    }

    [Fact]
    public void TheCopyThrottleIsATestSeamOnly()
    {
        int Throttle(string? e2e)
        {
            var variables = new Dictionary<string, string> { ["SE_COPY_THROTTLE_MS"] = "40" };
            if (e2e != null) variables["SE_E2E"] = e2e;
            return AppEnvironment.From(variables, @"C:\Users\me", @"C:\Users\me\AppData\Local").CopyThrottleMilliseconds;
        }
        Assert.Equal(40, Throttle("1"));
        Assert.Equal(0, Throttle(null));
    }
}
