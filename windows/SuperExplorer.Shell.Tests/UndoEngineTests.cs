using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

/// <summary>Undo and redo on real files in a throwaway folder; the Recycle Bin is a folder inside it. Nothing reaches the real bin.</summary>
public sealed class UndoEngineTests : IDisposable
{
    private readonly TempFolder temp = new();
    private readonly UndoDisk disk;
    private int ids;

    public UndoEngineTests() => disk = new UndoDisk(temp.At("Bin"), temp.At("Home"));

    public void Dispose() => temp.Dispose();

    private JournalEntry Entry(JournalOp op, params JournalItem[] items) => new(++ids, op, items, DateTime.UtcNow, false);

    private UndoStep Capture(JournalOp op, params JournalItem[] items) => UndoCapture.Capture(Entry(op, items), disk)!;

    private UndoOutcome Undo(UndoStep step) => Run(step, UndoDirection.Undo);
    private UndoOutcome Redo(UndoStep step) => Run(step, UndoDirection.Redo);

    private UndoOutcome Run(UndoStep step, UndoDirection direction)
    {
        var outcome = UndoEngine.Apply(step, direction, disk);
        if (outcome.Done.Count > 0)
        {
            step.Items = outcome.Done.ToList();
            step.IsDone = direction == UndoDirection.Redo;
        }
        return outcome;
    }

    [Fact]
    public void ARenameIsTakenBackAndDoneAgain()
    {
        var a = temp.File("a.txt", "one");
        var b = temp.At("b.txt");
        File.Move(a, b);
        var step = Capture(JournalOp.Rename, new JournalItem(a, b));
        Assert.Equal("Undo Rename", UndoWording.UndoTitle(step));

        var undo = Undo(step);
        Assert.Empty(undo.Failures);
        Assert.Equal("one", File.ReadAllText(a));
        Assert.False(File.Exists(b));
        Assert.Equal(JournalOp.Rename, Assert.Single(undo.Replays).Op);

        Assert.Empty(Redo(step).Failures);
        Assert.True(File.Exists(b));
        Assert.False(File.Exists(a));
    }

    [Fact]
    public void AMoveOfSeveralItemsComesBackTogetherInOneStep()
    {
        var folder = temp.Folder("Dest");
        var items = new List<JournalItem>();
        foreach (var name in new[] { "x.txt", "y.txt", "z.txt" })
        {
            var from = temp.File(name, name);
            var to = Path.Combine(folder, name);
            File.Move(from, to);
            items.Add(new JournalItem(from, to));
        }
        var step = Capture(JournalOp.Move, items.ToArray());
        Assert.Equal("Undo Move of 3 items", UndoWording.UndoTitle(step));
        var undo = Undo(step);
        Assert.Equal(3, undo.Done.Count);
        Assert.All(items, i => Assert.True(File.Exists(i.From)));
        Assert.Equal(3, Redo(step).Done.Count);
        Assert.All(items, i => Assert.True(File.Exists(i.To)));
    }

    [Fact]
    public void ReceivedItemsAreOneStepThatGoesToTheBinTogetherAndComesBackWithRedo()
    {
        var landed = new List<JournalItem>();
        foreach (var name in new[] { "report.pdf", "notes.txt" })
            landed.Add(new JournalItem(null, temp.File(@"Downloads\" + name, name)));
        Directory.CreateDirectory(temp.At(@"Downloads\Photos"));
        File.WriteAllText(temp.At(@"Downloads\Photos\1.jpg"), "p");
        landed.Add(new JournalItem(null, temp.At(@"Downloads\Photos")));

        var step = Capture(JournalOp.Receive, landed.ToArray());
        Assert.Equal(UndoKind.Create, step.Kind);
        Assert.Equal(3, step.Items.Count);
        Assert.Equal("Undo Receive of 3 items", UndoWording.UndoTitle(step));

        var undo = Undo(step);
        Assert.Empty(undo.Failures);
        Assert.Equal(3, undo.Done.Count);
        Assert.All(landed, i => Assert.False(File.Exists(i.To) || Directory.Exists(i.To)));
        Assert.Equal("Redo Receive of 3 items", UndoWording.RedoTitle(step));

        // redo is the bin's own put-back: the whole transfer, not a part of it
        var redo = Redo(step);
        Assert.Empty(redo.Failures);
        Assert.Equal(3, redo.Done.Count);
        Assert.True(File.Exists(landed[0].To) && File.Exists(landed[1].To) && File.Exists(temp.At(@"Downloads\Photos\1.jpg")));
    }

    [Fact]
    public void AReceivedFileIsNamedAloneAndOneThatChangedSinceIsLeftAlone()
    {
        var one = temp.File(@"Downloads\a.txt", "sent");
        var two = temp.File(@"Downloads\b.txt", "sent");
        var single = Capture(JournalOp.Receive, new JournalItem(null, one));
        Assert.Equal("Undo Receive of “a.txt”", UndoWording.UndoTitle(single));

        var step = Capture(JournalOp.Receive, new JournalItem(null, one), new JournalItem(null, two));
        File.WriteAllText(two, "edited by me since"); // the person worked on it
        var undo = Undo(step);
        Assert.Equal(UndoFailureReason.ChangedSince, Assert.Single(undo.Failures).Reason);
        Assert.True(File.Exists(two));
        Assert.Equal("edited by me since", File.ReadAllText(two));
        Assert.False(File.Exists(one));
    }

    [Fact]
    public void ATakenNameRefusesAndNothingIsOverwritten()
    {
        var a = temp.File("a.txt", "mine");
        var folder = temp.Folder("Dest");
        var moved = Path.Combine(folder, "a.txt");
        File.Move(a, moved);
        var step = Capture(JournalOp.Move, new JournalItem(a, moved));
        temp.File("a.txt", "somebody else's"); // took the name meanwhile

        var undo = Undo(step);
        Assert.True(undo.Retry);
        Assert.Equal(UndoFailureReason.NameTaken, Assert.Single(undo.Failures).Reason);
        Assert.Equal("somebody else's", File.ReadAllText(a));
        Assert.Equal("mine", File.ReadAllText(moved));
        // it may pass later: the step is still there and works once the name is free
        File.Delete(a);
        Assert.Empty(Undo(step).Failures);
        Assert.Equal("mine", File.ReadAllText(a));
    }

    [Fact]
    public void AMissingFolderRefusesButMayPass()
    {
        var folder = temp.Folder("Src");
        var a = temp.File(@"Src\a.txt");
        var to = temp.At("a.txt");
        File.Move(a, to);
        var step = Capture(JournalOp.Move, new JournalItem(a, to));
        Directory.Delete(folder);
        var undo = Undo(step);
        Assert.Equal(UndoFailureReason.FolderMissing, Assert.Single(undo.Failures).Reason);
        Assert.True(undo.Retry);
        Assert.True(File.Exists(to));
    }

    [Fact]
    public void ItemsAreFoundByIdentityNotByName()
    {
        var a = temp.File("a.txt", "mine");
        var b = temp.At("b.txt");
        File.Move(a, b);
        var step = Capture(JournalOp.Rename, new JournalItem(a, b));
        // renamed again behind our back: the item is still found, by its file id
        var c = temp.At("c.txt");
        File.Move(b, c);
        Assert.Empty(Undo(step).Failures);
        Assert.Equal("mine", File.ReadAllText(a));
        Assert.False(File.Exists(c));
    }

    [Fact]
    public void ADifferentItemUnderTheSameNameIsNeverTouched()
    {
        var a = temp.File("a.txt", "mine");
        var b = temp.At("b.txt");
        File.Move(a, b);
        var step = Capture(JournalOp.Rename, new JournalItem(a, b));
        File.Delete(b);
        temp.File("b.txt", "a stranger"); // another file now has the name
        var undo = Undo(step);
        Assert.Equal(UndoFailureReason.Replaced, Assert.Single(undo.Failures).Reason);
        Assert.True(undo.IsStale);
        Assert.Equal("a stranger", File.ReadAllText(b));
        Assert.False(File.Exists(a));
    }

    [Fact]
    public void AGoneItemIsStale()
    {
        var a = temp.File("a.txt");
        var b = temp.At("b.txt");
        File.Move(a, b);
        var step = Capture(JournalOp.Rename, new JournalItem(a, b));
        File.Delete(b);
        var undo = Undo(step);
        Assert.Equal(UndoFailureReason.Gone, Assert.Single(undo.Failures).Reason);
        Assert.True(undo.IsStale);
    }

    [Fact]
    public void ASwapOfNamesComesBackWhole()
    {
        var a = temp.File("a.txt", "A");
        var b = temp.File("b.txt", "B");
        var t = temp.At("t.txt");
        File.Move(a, t); File.Move(b, a); File.Move(t, b); // a swap: a.txt holds "B" now
        var step = Capture(JournalOp.Rename, new JournalItem(a, b), new JournalItem(b, a));
        var undo = Undo(step);
        Assert.Empty(undo.Failures);
        Assert.Equal("A", File.ReadAllText(a));
        Assert.Equal("B", File.ReadAllText(b));
        Assert.Empty(Redo(step).Failures);
        Assert.Equal("B", File.ReadAllText(a));
    }

    [Fact]
    public void ACaseOnlyRenameCanBeUndone()
    {
        var a = temp.File("name.txt");
        var b = temp.At("NAME.txt");
        File.Move(a, b);
        var step = Capture(JournalOp.Rename, new JournalItem(a, b));
        Assert.Empty(Undo(step).Failures);
        Assert.Equal("name.txt", Directory.GetFiles(temp.Path, "name.txt").Select(Path.GetFileName).Single());
    }

    [Fact]
    public void AnUndoneCopyGoesToTheBinOnlyWhileUnchanged()
    {
        var source = temp.File("a.txt", "one");
        var copy = temp.At("a - Copy.txt");
        File.Copy(source, copy);
        var step = Capture(JournalOp.Duplicate, new JournalItem(source, copy));
        Assert.Equal("Undo Duplicate of “a.txt”", UndoWording.UndoTitle(step));

        var undo = Undo(step);
        Assert.Empty(undo.Failures);
        Assert.False(File.Exists(copy));
        Assert.True(File.Exists(source));
        Assert.Single(Directory.GetFiles(temp.At("Bin")));
        Assert.Equal(JournalOp.Recycle, Assert.Single(undo.Replays).Op);

        // redo brings it back from the bin, then it is undoable again
        Assert.Empty(Redo(step).Failures);
        Assert.Equal("one", File.ReadAllText(copy));
        Assert.Empty(Undo(step).Failures);
        Assert.False(File.Exists(copy));
    }

    [Fact]
    public void ACopyThatChangedIsLeftAlone()
    {
        var source = temp.File("a.txt", "one");
        var copy = temp.At("a - Copy.txt");
        File.Copy(source, copy);
        var step = Capture(JournalOp.Duplicate, new JournalItem(source, copy));
        File.WriteAllText(copy, "edited by the user, longer");
        var undo = Undo(step);
        Assert.Equal(UndoFailureReason.ChangedSince, Assert.Single(undo.Failures).Reason);
        Assert.True(undo.IsStale);
        Assert.Equal("edited by the user, longer", File.ReadAllText(copy));
    }

    [Fact]
    public void ACopiedFolderTheUserWorkedInIsLeftAlone()
    {
        var folder = temp.Folder("Made");
        temp.File(@"Made\one.txt", "1");
        var step = Capture(JournalOp.Copy, new JournalItem(temp.At("Orig"), folder));
        temp.File(@"Made\two.txt", "2");
        Assert.Equal(UndoFailureReason.ChangedSince, Assert.Single(Undo(step).Failures).Reason);
        Assert.True(File.Exists(temp.At(@"Made\two.txt")));
    }

    [Fact]
    public void ANewFolderIsUndoneWhileEmptyAndWordedAsExplorerDoes()
    {
        var folder = temp.Folder("New folder");
        var step = Capture(JournalOp.NewFolder, new JournalItem(null, folder));
        Assert.Equal("Undo New folder", UndoWording.UndoTitle(step));
        Assert.Empty(Undo(step).Failures);
        Assert.False(Directory.Exists(folder));
        Assert.Equal("Redo New folder", UndoWording.RedoTitle(step));
        Assert.Empty(Redo(step).Failures);
        Assert.True(Directory.Exists(folder));
    }

    [Fact]
    public async Task ADeleteIsPutBackFromTheBinAndCanBeDeletedAgain()
    {
        var file = temp.File("gone.txt", "bye");
        var folder = temp.Folder("Folder");
        temp.File(@"Folder\inner.txt", "inner");
        var operations = new FileOperations { RecycleFolder = temp.At("Bin"), NoProgressWindow = true };
        var result = await operations.RecycleAsync([file, folder]);
        Assert.Empty(result.Failures);
        var step = Capture(JournalOp.Recycle, result.Done.ToArray());
        Assert.Equal("Undo Delete of 2 items", UndoWording.UndoTitle(step));

        var undo = Undo(step);
        Assert.Empty(undo.Failures);
        Assert.Equal("bye", File.ReadAllText(file));
        Assert.Equal("inner", File.ReadAllText(temp.At(@"Folder\inner.txt")));
        Assert.Empty(Directory.GetFileSystemEntries(temp.At("Bin")));

        Assert.Empty(Redo(step).Failures);
        Assert.False(File.Exists(file));
        Assert.Empty(Undo(step).Failures); // the bin's new name for it was learned
        Assert.True(File.Exists(file));
    }

    [Fact]
    public async Task ADeleteEmptiedFromTheBinIsStale()
    {
        var file = temp.File("gone.txt");
        var result = await new FileOperations { RecycleFolder = temp.At("Bin"), NoProgressWindow = true }.RecycleAsync([file]);
        var step = Capture(JournalOp.Recycle, result.Done.ToArray());
        File.Delete(result.Done[0].To!);
        var undo = Undo(step);
        Assert.Equal(UndoFailureReason.NotInBin, Assert.Single(undo.Failures).Reason);
        Assert.True(undo.IsStale);
    }

    [Fact]
    public async Task ADeleteWhoseNameWasTakenRefusesAndKeepsTheBinsCopy()
    {
        var file = temp.File("gone.txt", "mine");
        var result = await new FileOperations { RecycleFolder = temp.At("Bin"), NoProgressWindow = true }.RecycleAsync([file]);
        var step = Capture(JournalOp.Recycle, result.Done.ToArray());
        temp.File("gone.txt", "new one");
        var undo = Undo(step);
        Assert.True(undo.Retry);
        Assert.Equal("new one", File.ReadAllText(file));
        Assert.True(File.Exists(result.Done[0].To));
    }

    [Fact]
    public void AMergeIntoWhatWasThereIsNotUndoable()
    {
        var to = temp.Folder("Dest");
        Assert.Null(UndoCapture.Capture(Entry(JournalOp.Copy, new JournalItem(temp.At("x"), to, TargetExisted: true)), disk));
        Assert.Null(UndoCapture.Capture(Entry(JournalOp.Delete, new JournalItem(to, null)), disk));
        Assert.Null(UndoCapture.Capture(new JournalEntry(9, JournalOp.Move, [new JournalItem(to, to)], DateTime.UtcNow, IsReplay: true), disk));
    }

    [Fact]
    public void ACopyAcrossDrivesIsCopyCheckRemove()
    {
        // the engine's way across drives, run on one drive: the original goes only after the copy matched
        var folder = temp.Folder("Src");
        temp.File(@"Src\a.txt", "a");
        temp.File(@"Src\sub\b.txt", "b");
        var to = temp.At("Elsewhere");
        Assert.Null(disk.MoveAcrossDrives(folder, to));
        Assert.False(Directory.Exists(folder));
        Assert.Equal("b", File.ReadAllText(temp.At(@"Elsewhere\sub\b.txt")));
        // a taken name refuses and keeps the original
        var other = temp.Folder("Other");
        Assert.NotNull(disk.MoveAcrossDrives(other, to));
        Assert.True(Directory.Exists(other));
        Assert.Equal("a", File.ReadAllText(temp.At(@"Elsewhere\a.txt")));
    }
}
