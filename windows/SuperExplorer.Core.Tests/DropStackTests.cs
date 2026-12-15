namespace SuperExplorer.Core.Tests;

public class DropStackTests
{
    private static DropStack Of(params string[] paths) => new(paths);

    [Fact]
    public void CollectingKeepsOrderAndSkipsDuplicatesAndNonPaths()
    {
        var stack = new DropStack();
        var added = stack.Add([@"C:\a\one.txt", "relative.txt", @"C:\", "", @"c:\A\ONE.txt", @"D:\b\two.txt", @"C:\a\one.txt\"]);
        Assert.Equal([@"C:\a\one.txt", @"D:\b\two.txt"], stack.Paths);
        Assert.Equal(added.Paths, stack.Paths);
        Assert.Equal(0, added.LeftOut);
        Assert.True(stack.Contains(@"c:\a\ONE.TXT"));
        Assert.Empty(stack.Add([@"C:\a\one.txt"]).Paths);
    }

    [Fact]
    public void DecomposedAndPrecomposedSpellingsAreOneItem()
    {
        var stack = Of("C:\\Caf\u00e9\\a.txt", "C:\\cafe\u0301\\A.txt");
        Assert.Single(stack.Paths);
    }

    [Fact]
    public void RemoveAndClearSayWhetherTheyChangedAnything()
    {
        var stack = Of(@"C:\a", @"C:\b");
        Assert.False(stack.Remove(@"C:\zzz"));
        Assert.True(stack.Remove(@"c:\A"));
        Assert.Equal([@"C:\b"], stack.Paths);
        Assert.True(stack.Clear());
        Assert.False(stack.Clear());
        Assert.True(stack.IsEmpty);
    }

    [Fact]
    public void AStackHoldsAtMostMaxItemsAndCountsWhatDidNotFit()
    {
        var stack = new DropStack();
        var added = stack.Add(Enumerable.Range(0, DropStack.MaxItems + 25).Select(i => $@"C:\bulk\f{i}.txt"));
        Assert.Equal(DropStack.MaxItems, stack.Count);
        Assert.Equal(25, added.LeftOut);
        Assert.Equal(DropStack.MaxItems, added.Paths.Count);
    }

    [Fact]
    public void ItemsFollowRenamesAndMovesInnermostWins()
    {
        var stack = Of(@"C:\work\proj\a.txt", @"C:\work\proj\sub\b.txt", @"C:\work\project\c.txt", @"D:\x.txt");
        Assert.True(stack.Rebase([(@"C:\work\proj", @"C:\work\renamed"), (@"C:\work\proj\sub", @"C:\elsewhere")]));
        Assert.Equal([@"C:\work\renamed\a.txt", @"C:\elsewhere\b.txt", @"C:\work\project\c.txt", @"D:\x.txt"], stack.Paths);
        Assert.False(stack.Rebase([(@"C:\nothing", @"C:\else")]));
        // the item itself, in another case
        Assert.True(stack.Rebase([(@"d:\X.TXT", @"D:\y.txt")]));
        Assert.Equal(@"D:\y.txt", stack.Paths[3]);
    }

    [Fact]
    public void ARebaseNeverChainsMoves()
    {
        Assert.Equal(@"C:\b\f.txt", DropStackMoves.Rebase(@"C:\a\f.txt", [(@"C:\a", @"C:\b"), (@"C:\b", @"C:\c")]));
    }

    [Fact]
    public void RebaseFoldsTwoItemsThatLandInOnePlaceIntoOne()
    {
        var stack = Of(@"C:\a\x.txt", @"C:\b\x.txt");
        stack.Rebase([(@"C:\b\x.txt", @"C:\a\x.txt")]);
        Assert.Equal([@"C:\a\x.txt"], stack.Paths);
    }

    [Fact]
    public void ForgettingRecycledItemsTakesWhatIsInsideThemToo()
    {
        var stack = Of(@"C:\a\f.txt", @"C:\a\sub\g.txt", @"C:\ab\h.txt", @"C:\a", @"C:\keep.txt");
        Assert.True(stack.Forget([@"C:\a"]));
        Assert.Equal([@"C:\ab\h.txt", @"C:\keep.txt"], stack.Paths);
        Assert.False(stack.Forget([@"C:\nope"]));
        Assert.False(new DropStack().Forget([@"C:\a"]));
    }

    [Fact]
    public void MovesMatchWhateverTheCaseAndOnlyWholeComponents()
    {
        Assert.Equal(@"C:\new\f.txt", DropStackMoves.Rebase(@"c:\OLD\f.txt", [(@"C:\old", @"C:\new")]));
        Assert.Equal(@"C:\oldish\f.txt", DropStackMoves.Rebase(@"C:\oldish\f.txt", [(@"C:\old", @"C:\new")]));
        // a move of a root or onto itself is ignored
        Assert.Equal(@"C:\a", DropStackMoves.Rebase(@"C:\a", [(@"C:\", @"D:\"), (@"C:\a", @"c:\A")]));
    }

    [Fact]
    public void TenThousandNestedItemsAreWorkedOutAtOnce()
    {
        var stack = new DropStack(Enumerable.Range(0, 10_000).Select(i => $@"C:\deep\a\b\c\d\e\f{i}.txt"));
        var clock = System.Diagnostics.Stopwatch.StartNew();
        stack.Rebase([(@"C:\deep", @"C:\moved")]);
        stack.Forget([@"C:\moved\a\b"]);
        Assert.True(stack.IsEmpty);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(5));
    }

    [Fact]
    public void TheFileIsReadLeniently()
    {
        var file = DropStackFile.FromJson("""{"version":9,"items":[{"path":"C:\\a"},{"nope":1},5,{"path":""},{"path":"C:\\b"}],"keepAfterMove":"yes","extra":1}""");
        Assert.Equal([@"C:\a", @"C:\b"], file.Items);
        Assert.False(file.KeepAfterMove);
        Assert.True(file.Expanded);
        Assert.Empty(DropStackFile.FromJson("not json").Items);
        Assert.Empty(DropStackFile.FromJson("[1,2]").Items);
        Assert.Empty(DropStackFile.FromJson(null).Items);
    }

    [Fact]
    public void TheFileRoundTrips()
    {
        var saved = new DropStackFile([@"C:\a\b.txt", @"D:\c"], KeepAfterMove: true, Expanded: false);
        var read = DropStackFile.FromJson(saved.ToJson());
        Assert.Equal(saved.Items, read.Items);
        Assert.True(read.KeepAfterMove);
        Assert.False(read.Expanded);
    }

    [Fact]
    public void TheSummaryCountsFoldersAndFilesBytes()
    {
        var paths = new[] { @"C:\a\x.txt", @"C:\a\y.txt", @"C:\b\Folder", @"D:\c\z.bin" };
        var facts = new Dictionary<string, DropStackFacts>
        {
            [paths[0]] = new(false, 2048), [paths[1]] = new(false, 1024), [paths[2]] = new(true, null), [paths[3]] = new(false, null),
        };
        var summary = new DropStackSummary(paths, facts);
        Assert.Equal((4, 3, 3072L), (summary.Count, summary.Folders, summary.Bytes));
        Assert.True(summary.HasSizes && summary.HasFolders);
        Assert.Equal("4 items from 3 folders · 3 KB", summary.Text);
        Assert.NotNull(summary.Note);
        var bare = new DropStackSummary([@"C:\a\x"], new Dictionary<string, DropStackFacts>());
        Assert.Equal("1 item from 1 folder", bare.Text);
        Assert.Null(bare.Note);
    }

    [Fact]
    public void SourceFolderNameIsTheParentsName()
    {
        Assert.Equal("Documents", DropStack.SourceFolderName(@"C:\Users\me\Documents\a.txt"));
        Assert.Equal(@"C:\", DropStack.SourceFolderName(@"C:\a.txt"));
    }

    [Fact]
    public void WatchedFoldersAreTheParentsOnceInOrderAndCapped()
    {
        var stack = Of(@"C:\a\1", @"C:\b\2", @"c:\A\3", @"C:\c\4");
        Assert.Equal([@"C:\a", @"C:\b", @"C:\c"], stack.WatchedFolders(10));
        Assert.Equal([@"C:\a", @"C:\b"], stack.WatchedFolders(2));
    }

    [Fact]
    public void AMissingItemOnAMountedDriveIsGoneButOnAnUnpluggedOneIsOnlyAway()
    {
        Assert.Equal(DropStackCheck.Status.Present, DropStackCheck.StatusOf(DropStackCheck.Problem.None, false));
        Assert.Equal(DropStackCheck.Status.Missing, DropStackCheck.StatusOf(DropStackCheck.Problem.NotFound, true));
        Assert.Equal(DropStackCheck.Status.Offline, DropStackCheck.StatusOf(DropStackCheck.Problem.NotFound, false));
        // permission or I/O trouble never drops an item
        Assert.Equal(DropStackCheck.Status.Present, DropStackCheck.StatusOf(DropStackCheck.Problem.Other, true));
        Assert.Equal(DropStackCheck.Status.Present, DropStackCheck.StatusOf(DropStackCheck.Problem.Other, false));
    }

    [Fact]
    public void TheVolumeOfAPathIsItsDriveOrShare()
    {
        Assert.Equal(@"E:\", DropStackCheck.VolumeRoot(@"e:\x\y.txt"));
        Assert.Equal(@"\\srv\share", DropStackCheck.VolumeRoot(@"\\srv\share\x\y.txt"));
        Assert.Null(DropStackCheck.VolumeRoot("relative"));
        // a test's folder of drives: the folder inside it that holds the path
        Assert.Equal(@"C:\fx\Volumes\Usb", DropStackCheck.VolumeRoot(@"C:\fx\Volumes\Usb\a\b.txt", @"C:\fx\Volumes"));
        Assert.Null(DropStackCheck.VolumeRoot(@"C:\fx\Volumes", @"C:\fx\Volumes"));
        Assert.Equal(@"C:\", DropStackCheck.VolumeRoot(@"C:\fx\other.txt", @"C:\fx\Volumes"));
    }

    // MARK: transfers

    private static JournalItem Moved(string from, string to) => new(from, to);

    [Fact]
    public void RootsLeaveOutWhatIsInsideAnotherItem()
    {
        Assert.Equal([@"C:\a", @"C:\b\x.txt"], DropStackOutcome.Roots([@"C:\a", @"C:\a\in.txt", @"C:\b\x.txt", @"C:\A\deeper\y"]));
    }

    [Fact]
    public void AMoveThatWorkedEmptiesTheStackUnlessKept()
    {
        var stack = new[] { @"C:\a\x.txt", @"C:\b\y.txt" };
        var outcome = new DropStackOutcome(stack, [Moved(stack[0], @"C:\dest\x.txt"), Moved(stack[1], @"C:\dest\y.txt")], [], [], false);
        Assert.Equal(2, outcome.ArrivedCount);
        Assert.Empty(outcome.Remaining(DropStackMode.Move, keep: false));
        Assert.Equal([@"C:\dest\x.txt", @"C:\dest\y.txt"], outcome.Remaining(DropStackMode.Move, keep: true));
        // a copy never changes the stack
        Assert.Equal(stack, outcome.Remaining(DropStackMode.Copy, keep: false));
        Assert.Equal([@"C:\dest\x.txt", @"C:\dest\y.txt"], outcome.ArrivedPaths);
    }

    [Fact]
    public void NameClashesAreReadFromTheResultNotGuessed()
    {
        var stack = new[] { @"C:\a\x.txt" };
        var outcome = new DropStackOutcome(stack, [Moved(stack[0], @"C:\dest\x (2).txt")], [], [], false);
        Assert.Equal(@"C:\dest\x (2).txt", outcome.ArrivalOf(@"c:\A\X.txt"));
        Assert.Equal([@"C:\dest\x (2).txt"], outcome.Remaining(DropStackMode.Move, keep: true));
    }

    [Fact]
    public void FailedItemsStayWhereTheyAreWithTheirReason()
    {
        var stack = new[] { @"C:\a\x.txt", @"C:\a\locked.txt" };
        var outcome = new DropStackOutcome(stack, [Moved(stack[0], @"C:\dest\x.txt")],
            [new FileOpFailure(stack[1], FailureReason.InUse)], [], false);
        Assert.Equal([stack[1]], outcome.Remaining(DropStackMode.Move, keep: false));
        Assert.Equal(stack[1], Assert.Single(outcome.Failures).Path);
        Assert.Contains("in use", outcome.Failures[0].Sentence);
        Assert.Equal("Moved “x.txt” to dest. 1 item could not be moved.", outcome.Message(DropStackMode.Move, "dest"));
    }

    [Fact]
    public void AMoveThatCouldNotRemoveTheOriginalStaysAsItWas()
    {
        var stack = new[] { @"C:\a\x.txt" };
        var outcome = new DropStackOutcome(stack, [Moved(stack[0], @"D:\dest\x.txt")], [new FileOpFailure(stack[0], FailureReason.AccessDenied)], [], false);
        Assert.Equal(stack, outcome.Remaining(DropStackMode.Move, keep: true));
        Assert.Equal(0, outcome.ArrivedCount);
    }

    [Fact]
    public void AnItemAlreadyInTheDestinationLeavesTheStackWithoutBeingAnError()
    {
        var stack = new[] { @"C:\dest\x.txt" };
        var outcome = new DropStackOutcome(stack, [], [], [@"c:\DEST\x.txt"], false);
        Assert.Equal(1, outcome.AlreadyCount);
        Assert.Empty(outcome.Remaining(DropStackMode.Move, keep: false));
        Assert.Equal(stack, outcome.Remaining(DropStackMode.Move, keep: true));
        Assert.Equal("“x.txt” is already in dest.", outcome.Message(DropStackMode.Move, "dest"));
    }

    [Fact]
    public void AnItemInsideAMovedFolderTravelsWithIt()
    {
        var stack = new[] { @"C:\a\Folder", @"C:\a\Folder\in.txt", @"C:\a\Folder\deep\d.txt" };
        var outcome = new DropStackOutcome(stack, [Moved(stack[0], @"C:\dest\Folder (2)")], [], [], false);
        Assert.Equal([@"C:\dest\Folder (2)", @"C:\dest\Folder (2)\in.txt", @"C:\dest\Folder (2)\deep\d.txt"], outcome.Remaining(DropStackMode.Move, keep: true));
        Assert.Empty(outcome.Remaining(DropStackMode.Move, keep: false));
    }

    [Fact]
    public void ItemsTheTransferWasNotHandedStayInTheirPlaceInTheStack()
    {
        var all = new[] { @"C:\a\1", @"C:\away\2", @"C:\a\3" };
        var handed = new[] { all[0], all[2] };
        var outcome = new DropStackOutcome(handed, [Moved(all[0], @"C:\d\1"), Moved(all[2], @"C:\d\3")], [], [], false);
        Assert.Equal([all[1]], outcome.Updated(all, DropStackMode.Move, keep: false));
        Assert.Equal([@"C:\d\1", all[1], @"C:\d\3"], outcome.Updated(all, DropStackMode.Move, keep: true));
        Assert.Equal(all, outcome.Updated(all, DropStackMode.Copy, keep: false));
    }

    [Fact]
    public void ACancelledTransferKeepsWhatItNeverReachedWithoutAnError()
    {
        var stack = new[] { @"C:\a\1", @"C:\a\2", @"C:\a\3" };
        var outcome = new DropStackOutcome(stack, [Moved(stack[0], @"C:\d\1")], [], [], cancelled: true);
        Assert.Equal(2, outcome.UntouchedCount);
        Assert.Equal(0, outcome.FailedCount);
        Assert.Equal([stack[1], stack[2]], outcome.Remaining(DropStackMode.Move, keep: false));
        Assert.Equal("Moved “1” to d. Cancelled: 2 items not moved.", outcome.Message(DropStackMode.Move, "d"));
        var none = new DropStackOutcome(stack, [], [], [], cancelled: true);
        Assert.Equal("Cancelled: nothing was copied.", none.Message(DropStackMode.Copy, "d"));
    }

    [Fact]
    public void TheMessageSaysWhatHappenedInPlainWords()
    {
        var stack = new[] { @"C:\a\1.txt", @"C:\a\2.txt", @"C:\a\3.txt" };
        var all = new DropStackOutcome(stack, stack.Select(s => Moved(s, @"C:\d\" + PathUtil.Name(s))).ToList(), [], [], false);
        Assert.Equal("Copied 3 items to d.", all.Message(DropStackMode.Copy, "d"));
        var failed = new DropStackOutcome(stack, [], stack.Take(2).Select(s => new FileOpFailure(s, FailureReason.NotFound)).ToList(), [], false);
        Assert.Equal("Nothing was moved. 2 items could not be moved.", failed.Message(DropStackMode.Move, "d"));
        var nothing = new DropStackOutcome(stack, [], [], [], false);
        Assert.Equal("Nothing was moved.", nothing.Message(DropStackMode.Move, "d"));
    }

    // MARK: dragging the stack out

    private static readonly DateTime T0 = new(2026, 12, 15, 10, 0, 0, DateTimeKind.Utc);

    [Fact]
    public void WhileTheDragIsInFlightAMoveOfItsFilesIsItsDrop()
    {
        var drag = new DropStackDrag([@"C:\a\1", @"C:\a\2"], generation: 7);
        Assert.Equal(DropStackDrag.Verdict.Ours, drag.Judge([@"C:\a\1"], T0, 7));
        Assert.Equal(DropStackDrag.Verdict.Ours, drag.Judge([@"c:\A\1", @"C:\a\2"], T0, 7));
        // a file the drag did not carry: some other move
        Assert.Equal(DropStackDrag.Verdict.NotOurs, drag.Judge([@"C:\a\1", @"C:\other"], T0, 7));
        Assert.Equal(DropStackDrag.Verdict.NotOurs, drag.Judge([], T0, 7));
    }

    [Fact]
    public void ADragStillCountedInFlightIsOverOnceAnotherDragBegan()
    {
        var drag = new DropStackDrag([@"C:\a\1"], generation: 7);
        Assert.Equal(DropStackDrag.Verdict.Expired, drag.Judge([@"C:\a\1"], T0, 8));
    }

    [Fact]
    public void ADragThatEndedWithoutMovingHasNoDropToMatch()
    {
        var drag = new DropStackDrag([@"C:\a\1"], 1);
        Assert.False(drag.Ended(moved: false, T0));
    }

    [Fact]
    public void AfterAMoveTheDropMayComeAMomentLaterButNotAfterAnotherDragBegan()
    {
        var drag = new DropStackDrag([@"C:\a\1"], 1);
        Assert.True(drag.Ended(moved: true, T0));
        Assert.Equal(DropStackDrag.Verdict.Ours, drag.Judge([@"C:\a\1"], T0.AddSeconds(5), 1));
        Assert.Equal(DropStackDrag.Verdict.Expired, drag.Judge([@"C:\a\1"], T0.AddSeconds(7), 1));
        Assert.Equal(DropStackDrag.Verdict.Expired, drag.Judge([@"C:\a\1"], T0.AddSeconds(1), 2));
    }

    [Fact]
    public void OnlyTheDropsOwnTransferKeepsTheMomentOpen()
    {
        var drag = new DropStackDrag([@"C:\a\1"], 1, transfersRunning: [1]);
        drag.Ended(moved: true, T0);
        // a long copy that was already running does not count; one begun since the drag did
        Assert.False(drag.DropTransferRunning(new HashSet<int> { 1 }));
        Assert.True(drag.DropTransferRunning(new HashSet<int> { 1, 2 }));
        Assert.Equal(DropStackDrag.Verdict.Ours, drag.Judge([@"C:\a\1"], T0.AddSeconds(60), 1, transferRunning: true));
        // once the grace is over the drop's transfers are fixed: a transfer begun later is somebody else's
        drag.CloseGrace(new HashSet<int> { 1, 2 });
        Assert.True(drag.DropTransferRunning(new HashSet<int> { 2 }));
        Assert.False(drag.DropTransferRunning(new HashSet<int> { 1, 3 }));
    }
}
