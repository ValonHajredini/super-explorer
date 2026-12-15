using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

public sealed class UndoHistoryTests
{
    private static UndoStep Step(JournalOp op = JournalOp.Rename, string from = @"C:\a\x.txt", string to = @"C:\a\y.txt") => new()
    {
        Op = op, Kind = UndoKind.Move,
        Items = [new UndoItem { Done = new UndoPlace(to), Undone = new UndoPlace(from) }],
    };

    private static UndoOutcome Done(UndoStep step) => new(step.Items, [], []);
    private static UndoOutcome Refused(UndoFailureReason why) =>
        new([], [new UndoFailure(@"C:\a\y.txt", why, "")], []);

    [Fact]
    public async Task UndoMovesAStepToRedoAtOnceAndANewStepClearsRedo()
    {
        var history = new UndoHistory();
        var step = Step();
        history.Register(step);
        Assert.Equal("Undo Rename", history.UndoTitle);
        Assert.False(history.CanRedo);

        var result = await history.UndoAsync((s, d) => Task.FromResult(Done(s)));
        Assert.NotNull(result);
        Assert.False(history.CanUndo);
        Assert.Equal("Redo Rename", history.RedoTitle);
        Assert.False(step.IsDone);

        history.Register(Step());
        Assert.False(history.CanRedo); // a new operation ends the redo line
    }

    [Fact]
    public async Task AStaleStepLeavesTheHistory()
    {
        var history = new UndoHistory();
        history.Register(Step());
        history.Register(Step(JournalOp.Move));
        await history.UndoAsync((s, d) => Task.FromResult(Refused(UndoFailureReason.Gone)));
        Assert.Equal(1, history.Levelled);
        Assert.Equal(0, history.Redoable);
        Assert.Equal("Undo Rename", history.UndoTitle);
    }

    [Fact]
    public async Task ARefusalThatMayPassLeavesTheHistoryAsItWas()
    {
        var history = new UndoHistory();
        var step = Step();
        history.Register(step);
        var result = await history.UndoAsync((s, d) => Task.FromResult(Refused(UndoFailureReason.NameTaken)));
        Assert.True(result!.Outcome.Retry);
        Assert.Same(step, history.NextUndo);
        Assert.Equal(0, history.Redoable);
        Assert.True(history.CanUndo);
    }

    [Fact]
    public async Task OnlyWhatWasDoneGoesToRedo()
    {
        var history = new UndoHistory();
        var step = new UndoStep
        {
            Op = JournalOp.Move, Kind = UndoKind.Move,
            Items = [new() { Done = new(@"C:\b\1"), Undone = new(@"C:\a\1") }, new() { Done = new(@"C:\b\2"), Undone = new(@"C:\a\2") }],
        };
        history.Register(step);
        await history.UndoAsync((s, d) => Task.FromResult(new UndoOutcome([s.Items[0]], [new UndoFailure(@"C:\a\2", UndoFailureReason.NameTaken, "")], [])));
        Assert.Equal("Redo Move of “1”", history.RedoTitle);
    }

    [Fact]
    public async Task NothingRunsWhileAStepRunsAndTheLevelsAreFifty()
    {
        var history = new UndoHistory();
        for (var i = 0; i < 60; i++) history.Register(Step());
        Assert.Equal(UndoHistory.Levels, history.Levelled);
        var gate = new TaskCompletionSource<UndoOutcome>();
        var first = history.UndoAsync((s, d) => gate.Task);
        Assert.True(history.Busy);
        Assert.False(history.CanUndo);
        Assert.Null(await history.UndoAsync((s, d) => throw new InvalidOperationException("must not run")));
        gate.SetResult(Done(history.NextUndo!));
        await first;
        Assert.False(history.Busy);
    }

    [Fact]
    public void Wording()
    {
        UndoStep Of(JournalOp op, UndoKind kind, params string[] names) => new()
        {
            Op = op, Kind = kind,
            Items = names.Select(n => new UndoItem { Done = new UndoPlace(@"C:\f\" + n), Undone = new UndoPlace(@"C:\g\" + n) }).ToList(),
        };
        Assert.Equal("Undo Move of “a.txt”", UndoWording.UndoTitle(Of(JournalOp.Move, UndoKind.Move, "a.txt")));
        Assert.Equal("Undo Move of 3 items", UndoWording.UndoTitle(Of(JournalOp.Move, UndoKind.Move, "a", "b", "c")));
        Assert.Equal("Undo Rename", UndoWording.UndoTitle(Of(JournalOp.Rename, UndoKind.Move, "a")));
        Assert.Equal("Redo Delete", UndoWording.RedoTitle(Of(JournalOp.Recycle, UndoKind.Recycle, "a")));
        Assert.Equal("Undo Delete of 2 items", UndoWording.UndoTitle(Of(JournalOp.Recycle, UndoKind.Recycle, "a", "b")));
        Assert.Equal("Undo New folder", UndoWording.UndoTitle(Of(JournalOp.NewFolder, UndoKind.Create, "New folder")));
        Assert.Equal("Undo Copy of 2 items", UndoWording.UndoTitle(Of(JournalOp.Copy, UndoKind.Create, "a", "b")));
        Assert.Equal("Undo", UndoWording.UndoTitle(null));
        Assert.Equal("Couldn’t undo the move of “a.txt”.", UndoWording.Title(UndoDirection.Undo, Of(JournalOp.Move, UndoKind.Move, "a.txt")));
        Assert.Contains("already an item named “a.txt”", UndoWording.Sentence(new UndoFailure(@"C:\g\a.txt", UndoFailureReason.NameTaken, "")));
    }
}

public sealed class PathRebaseTests
{
    private static PathMove M(string a, string b) => new(a, b);

    [Fact]
    public void WholeComponentsOnlyAndInnermostWins()
    {
        Assert.Equal(@"C:\x\b\f.txt", PathRebase.Rebase(@"C:\a\b\f.txt", [M(@"C:\a", @"C:\x")]));
        Assert.Equal(@"C:\a\bc", PathRebase.Rebase(@"C:\a\bc", [M(@"C:\a\b", @"C:\z")])); // "bc" is not inside "b"
        Assert.Equal(@"C:\z\f", PathRebase.Rebase(@"C:\a\b\f", [M(@"C:\a", @"C:\x"), M(@"C:\a\b", @"C:\z")]));
        Assert.Equal(@"C:\z\f", PathRebase.Rebase(@"C:\a\b\f", [M(@"C:\a\b", @"C:\z"), M(@"C:\a", @"C:\x")]));
    }

    [Fact]
    public void NeverChains()
    {
        // a → b and b → c made together: what was at a is at b, not c
        Assert.Equal(@"C:\b", PathRebase.Rebase(@"C:\a", [M(@"C:\a", @"C:\b"), M(@"C:\b", @"C:\c")]));
        Assert.Equal(@"C:\c", PathRebase.Rebase(@"C:\b", [M(@"C:\a", @"C:\b"), M(@"C:\b", @"C:\c")]));
    }

    [Fact]
    public void ACaseOnlyChangeIsAMove()
    {
        Assert.Equal(@"C:\Proj\f", PathRebase.Rebase(@"C:\proj\f", [M(@"C:\proj", @"C:\Proj")]));
    }

    [Fact]
    public void AMoveToItselfOrOfARootChangesNothing()
    {
        Assert.Equal(@"C:\a\f", PathRebase.Rebase(@"C:\a\f", [M(@"C:\a", @"C:\a"), M(@"C:\", @"D:\")]));
    }
}

public sealed class FollowMovesSeamTests
{
    private static JournalEntry Entry(JournalOp op, params JournalItem[] items) => new(1, op, items, DateTime.UtcNow, false);

    [Fact]
    public void FollowersHearMovesAndTrashedInRegistrationOrder()
    {
        var follow = new FollowMoves();
        var heard = new List<string>();
        follow.Register("a", onMoves: (m, _) => heard.Add("a moves " + m[0].To), onTrashed: (t, _) => heard.Add("a trashed " + t[0]));
        follow.Register("b", onMoves: (m, _) => heard.Add("b moves " + m.Count));
        var journal = new FileJournal();
        follow.Attach(journal);
        journal.Record(JournalOp.Rename, [new JournalItem(@"C:\x", @"C:\y")]);
        journal.Record(JournalOp.Recycle, [new JournalItem(@"C:\y", @"C:\bin\1")]);
        journal.Record(JournalOp.Copy, [new JournalItem(@"C:\y", @"C:\z")]); // not a move
        Assert.Equal(["a moves C:\\y", "b moves 1", "a trashed C:\\y"], heard);
    }

    [Fact]
    public void ImmediateHandlersRunInlineOnTheOwnerThreadAndOthersArePosted()
    {
        var follow = new FollowMoves();
        var posted = new List<Action>();
        follow.Post = posted.Add;
        var order = new List<string>();
        follow.Register("late", onMoves: (_, _) => order.Add("late"));
        follow.Register("now", onMoves: (_, _) => order.Add("now"), immediate: true);
        follow.Handle(Entry(JournalOp.Move, new JournalItem(@"C:\x", @"C:\y")));
        Assert.Equal(["now"], order);
        Assert.Single(posted);
        posted[0]();
        Assert.Equal(["now", "late"], order);
    }

    [Fact]
    public void ReplaysAreHeardAndAFailingFollowerDoesNotStopTheOthers()
    {
        var follow = new FollowMoves();
        var heard = 0;
        follow.Register("bad", onMoves: (_, _) => throw new InvalidOperationException());
        follow.Register("good", onMoves: (_, e) => { heard++; Assert.True(e.IsReplay); });
        follow.Handle(new JournalEntry(2, JournalOp.Move, [new JournalItem(@"C:\x", @"C:\y")], DateTime.UtcNow, true));
        Assert.Equal(1, heard);
        Assert.Equal(1, follow.Failures);
    }

    [Fact]
    public void AnItemThatStayedIsNoMove()
    {
        Assert.Empty(FollowMoves.MovesOf(Entry(JournalOp.Move, new JournalItem(@"C:\x", @"C:\x"), new JournalItem(null, @"C:\n"))));
    }
}

public sealed class FileStampTests : IDisposable
{
    private readonly string root = Path.Combine(Path.GetTempPath(), "se-stamp-" + Guid.NewGuid().ToString("N")[..8]);

    public FileStampTests() => Directory.CreateDirectory(root);
    public void Dispose() { try { Directory.Delete(root, true); } catch (IOException) { } }

    [Fact]
    public void ChangesWhenNamesSizesOrTimesUnderItChange()
    {
        var folder = Path.Combine(root, "F");
        Directory.CreateDirectory(Path.Combine(folder, "sub"));
        File.WriteAllText(Path.Combine(folder, "a.txt"), "1");
        File.WriteAllText(Path.Combine(folder, "sub", "b.txt"), "22");
        var stamp = FileStamp.Of(folder);
        Assert.NotNull(stamp);
        Assert.Equal(stamp, FileStamp.Of(folder));

        File.WriteAllText(Path.Combine(folder, "desktop.ini"), "[.ShellClassInfo]"); // Windows' own
        Assert.Equal(stamp, FileStamp.Of(folder));

        File.WriteAllText(Path.Combine(folder, "sub", "c.txt"), "x");
        var added = FileStamp.Of(folder);
        Assert.NotEqual(stamp, added);
        File.Delete(Path.Combine(folder, "sub", "c.txt"));
        Assert.Equal(stamp, FileStamp.Of(folder)); // a folder's own time does not count

        File.WriteAllText(Path.Combine(folder, "a.txt"), "11"); // size
        Assert.NotEqual(stamp, FileStamp.Of(folder));
    }

    [Fact]
    public void AFileAndAMissingPath()
    {
        var file = Path.Combine(root, "f.txt");
        File.WriteAllText(file, "x");
        var stamp = FileStamp.Of(file);
        File.SetLastWriteTimeUtc(file, DateTime.UtcNow.AddHours(-3));
        Assert.NotEqual(stamp, FileStamp.Of(file));
        Assert.Null(FileStamp.Of(Path.Combine(root, "none")));
    }
}

public sealed class StoresFollowMovesTests
{
    [Fact]
    public void TheViewChoiceOfAMovedFolderAndOfTheFoldersInsideGoesWithIt()
    {
        var memory = new FolderViewMemory();
        memory.Remember("icons", @"C:\a\Photos");
        memory.Remember("icons", @"C:\a\Photos\Trip");
        memory.Remember("list", @"C:\a\Other");
        Assert.True(memory.Rebase([new PathMove(@"C:\a\Photos", @"C:\b\Pictures")]));
        Assert.Equal("icons", memory.ModeFor(@"C:\b\Pictures"));
        Assert.Equal("icons", memory.ModeFor(@"C:\b\Pictures\Trip"));
        Assert.Null(memory.ModeFor(@"C:\a\Photos"));
        Assert.Equal("list", memory.ModeFor(@"C:\a\Other"));
        Assert.False(memory.Rebase([new PathMove(@"C:\zz", @"C:\yy")]));
        Assert.Equal(3, memory.Count);
    }

    [Fact]
    public void LauncherSetsFollowAMovedFolder()
    {
        var set = new LauncherSet([], true);
        var settings = new LauncherSettings().With(@"C:\p\proj", set).With(@"C:\p\proj\sub", set).With(@"C:\p\projx", set);
        var moved = settings.Rebase([new PathMove(@"C:\p\proj", @"C:\q\proj2")]);
        Assert.Contains(@"C:\q\proj2", moved.Sets.Keys);
        Assert.Contains(@"C:\q\proj2\sub", moved.Sets.Keys);
        Assert.Contains(@"C:\p\projx", moved.Sets.Keys); // "projx" is not inside "proj"
        Assert.Equal(3, moved.Sets.Count);
        Assert.Same(settings, settings.Rebase([new PathMove(@"C:\none", @"C:\else")]));
    }
}
