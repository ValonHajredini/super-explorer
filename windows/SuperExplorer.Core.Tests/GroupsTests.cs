namespace SuperExplorer.Core.Tests;

public class GroupBookTests
{
    private const string P = @"C:\p";

    private static GroupBook Book(out FolderGroup g, params string[] folders)
    {
        var book = new GroupBook();
        g = book.Create("g1", "Work", GroupColor.Blue, P, folders);
        return book;
    }

    [Fact]
    public void AFolderLivesInOneGroup()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b");
        var other = book.Create("g2", "Other", GroupColor.Red, P, [@"C:\P\A\"]);
        Assert.Equal([@"C:\p\b"], g.Paths);
        Assert.Equal([@"C:\P\A"], other.Paths);
        Assert.Equal("g2", book.Holding(@"c:\p\a")!.Id);
    }

    [Fact]
    public void ColorsRotateThroughTheFolder()
    {
        var book = new GroupBook();
        Assert.Equal(GroupColor.Blue, book.SuggestedColor(P));
        book.Create("1", "a", GroupColor.Blue, P, []);
        Assert.Equal(GroupColor.Orange, book.SuggestedColor(P));
        Assert.Equal(GroupColor.Blue, book.SuggestedColor(@"C:\elsewhere"));
        foreach (var (c, i) in GroupColors.PickOrder.Skip(1).Select((c, i) => (c, i))) book.Create("x" + i, "n" + i, c, P, []);
        Assert.Contains(book.SuggestedColor(P), GroupColors.PickOrder); // all used: it still answers
    }

    [Fact]
    public void NamesAreUniqueInTheirFolder()
    {
        var book = new GroupBook();
        Assert.Equal("New group", book.UniqueName(P));
        book.Create("1", "", GroupColor.Blue, P, []);
        Assert.Equal("New group", book.Groups[0].Name);
        Assert.Equal("New group 2", book.UniqueName(P));
        book.Create("2", "  ", GroupColor.Blue, P, []);
        Assert.Equal("New group 2", book.Groups[1].Name);
        Assert.Equal("New group 3", book.UniqueName(P));
        Assert.Equal("New group", book.UniqueName(@"C:\other"));
    }

    [Fact]
    public void ABlankRenameIsIgnored()
    {
        var book = Book(out var g);
        Assert.False(book.Rename("g1", "   "));
        Assert.Equal("Work", g.Name);
        Assert.True(book.Rename("g1", " Play "));
        Assert.Equal("Play", g.Name);
        Assert.False(book.Rename("g1", "Play"));
        Assert.False(book.Rename("nope", "x"));
    }

    [Fact]
    public void FoldersHiddenInTheirGroupsFolderOnly()
    {
        var book = Book(out _, @"C:\p\a");
        Assert.Contains(GroupBook.Key(@"C:\P\A"), book.HiddenKeys(@"c:\p\"));
        Assert.Empty(book.HiddenKeys(@"C:\q"));
    }

    [Fact]
    public void TheHidingSignatureIgnoresNamesAndColours()
    {
        var book = Book(out _, @"C:\p\a");
        var before = book.HidingSignature();
        book.Rename("g1", "x");
        book.Recolor("g1", GroupColor.Red);
        book.AddFolders("g1", [new GroupFolder(@"C:\p\a", "1:2")]);
        Assert.Equal(before, book.HidingSignature());
        book.AddFolders("g1", [new GroupFolder(@"C:\p\b")]);
        Assert.NotEqual(before, book.HidingSignature());
    }

    [Fact]
    public void RemoveAndUngroup()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b");
        Assert.True(book.RemoveFolder("g1", @"C:\P\A"));
        Assert.False(book.RemoveFolder("g1", @"C:\p\a"));
        Assert.Equal([@"C:\p\b"], g.Paths);
        Assert.True(book.Ungroup("g1"));
        Assert.False(book.Ungroup("g1"));
        Assert.Empty(book.Groups);
    }

    [Fact]
    public void RebaseFollowsFoldersAndTheParent()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b");
        Assert.True(book.Rebase(path => GroupMoves.Rebase(path, [new PathMove(@"C:\p\a", @"C:\p\z")])));
        Assert.Equal([@"C:\p\z", @"C:\p\b"], g.Paths);
        Assert.True(book.Rebase(path => GroupMoves.Rebase(path, [new PathMove(@"C:\p", @"D:\q")])));
        Assert.Equal(@"D:\q", g.Parent);
        Assert.Equal([@"D:\q\z", @"D:\q\b"], g.Paths);
        Assert.False(book.Rebase(path => path));
    }

    [Fact]
    public void RebaseHoldsAFolderOnceWhenTwoLandTogether()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b");
        book.Rebase(path => path.EndsWith(@"\b") ? @"C:\p\a" : path);
        Assert.Equal([@"C:\p\a"], g.Paths);
    }

    [Fact]
    public void MoveRebaseInnermostWinsAndNeverChains()
    {
        PathMove[] moves = [new(@"C:\a", @"C:\b"), new(@"C:\a\x", @"C:\c"), new(@"C:\b", @"C:\d")];
        Assert.Equal(@"C:\c\y", GroupMoves.Rebase(@"C:\a\x\y", moves));
        Assert.Equal(@"C:\b\w", GroupMoves.Rebase(@"C:\a\w", moves)); // not on to D:
        Assert.Equal(@"C:\ab", GroupMoves.Rebase(@"C:\ab", moves)); // a name that merely starts the same
        Assert.Equal(@"C:\a", GroupMoves.Rebase(@"C:\a", [new PathMove(@"C:\a", @"C:\a")]));
    }

    [Fact]
    public void TrashedFoldersLeaveTheirGroupAndAnEmptiedGroupGoes()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b");
        var mine = book.Create("g2", "Mine", GroupColor.Red, P, []); // emptied by the user from the start: stays
        Assert.True(book.Forget([@"C:\P\a"]));
        Assert.Equal([@"C:\p\b"], g.Paths);
        Assert.True(book.Forget([@"C:\p\b"]));
        Assert.Equal(["g2"], book.Groups.Select(x => x.Id).ToArray());
        Assert.NotNull(book.Group(mine.Id));
        Assert.False(book.Forget([]));
    }

    [Fact]
    public void ATrashedAncestorTakesThePartsAndAGroupLivingInIt()
    {
        var book = Book(out _, @"C:\p\a\deep", @"C:\p\b");
        book.Create("g2", "Inside", GroupColor.Red, @"C:\p\a", [@"C:\p\a\k"]);
        Assert.True(book.Forget([@"C:\p\a"]));
        Assert.Equal(["g1"], book.Groups.Select(x => x.Id).ToArray());
        Assert.Equal([@"C:\p\b"], book.Groups[0].Paths);
        book.Forget([@"C:\p\bb"]); // not inside
        Assert.Single(book.Groups[0].Folders);
    }

    [Fact]
    public void ResolutionsMoveGoneAndKeepWaiting()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b", @"C:\p\c");
        var lookup = new GroupLookup();
        lookup.Folders[GroupBook.Key(@"C:\p\a")] = new GroupFolderResolution.Found(@"C:\p\a2", "1:ab");
        lookup.Folders[GroupBook.Key(@"C:\p\b")] = GroupFolderResolution.GoneValue;
        lookup.Folders[GroupBook.Key(@"C:\p\c")] = GroupFolderResolution.UnreachableValue;
        Assert.True(book.Apply(lookup));
        Assert.Equal([@"C:\p\a2", @"C:\p\c"], g.Paths);
        Assert.Equal("1:ab", g.Folders[0].Id);
        Assert.False(book.Apply(new GroupLookup()));
    }

    [Fact]
    public void AGroupThatLostEveryFolderToGoneGoes()
    {
        var book = Book(out _, @"C:\p\a");
        var lookup = new GroupLookup();
        lookup.Folders[GroupBook.Key(@"C:\p\a")] = GroupFolderResolution.GoneValue;
        Assert.True(book.Apply(lookup));
        Assert.Empty(book.Groups);
    }

    [Fact]
    public void AGroupFollowsItsFolderWhenItWasRenamedBehindOurBack()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b");
        var lookup = new GroupLookup();
        lookup.MissingParents.Add(GroupBook.Key(P));
        lookup.Folders[GroupBook.Key(@"C:\p\a")] = new GroupFolderResolution.Found(@"C:\q\a");
        lookup.Folders[GroupBook.Key(@"C:\p\b")] = new GroupFolderResolution.Found(@"C:\q\b");
        book.Apply(lookup);
        Assert.Equal(@"C:\q", g.Parent);
        Assert.Equal([@"C:\q\a", @"C:\q\b"], g.Paths);
    }

    [Fact]
    public void TwoLookupsEndingAtOnePlaceHoldItOnce()
    {
        var book = Book(out var g, @"C:\p\a", @"C:\p\b");
        var lookup = new GroupLookup();
        lookup.Folders[GroupBook.Key(@"C:\p\b")] = new GroupFolderResolution.Found(@"C:\p\a");
        book.Apply(lookup);
        Assert.Equal([@"C:\p\a"], g.Paths);
    }

    [Fact]
    public void TheFileRoundTripsAndReadsLeniently()
    {
        var book = Book(out var g, @"C:\p\a");
        g.Folders[0] = g.Folders[0] with { Id = "1:2" };
        g.ShowInSidebar = false;
        var back = GroupBook.FromJson(book.ToJson());
        Assert.True(book.SameAs(back));

        const string damaged = """
            {"groups":[
              {"id":"ok","name":"Fine","color":"mauve","parent":"C:\\p","folders":[{"path":"C:\\p\\a"},{"path":"relative"},{"path":"C:\\p\\a"}]},
              {"id":"ok","name":"Same id","parent":"C:\\p"},
              {"name":"No id","parent":"C:\\p"},
              {"id":"rel","name":"Relative parent","parent":"p"},
              {"id":"blank","name":"  ","parent":"C:\\p","folders":[{"path":"C:\\p\\a"},{"path":"C:\\p\\b"}]},
              7, {"id":"bad","parent":3}
            ]}
            """;
        var read = GroupBook.FromJson(damaged);
        Assert.Equal(["ok", "blank"], read.Groups.Select(x => x.Id).ToArray());
        Assert.Equal(GroupColor.Blue, read.Groups[0].Color); // unknown colour
        Assert.True(read.Groups[0].ShowInSidebar);
        Assert.Equal([@"C:\p\a"], read.Groups[0].Paths); // once, absolute only
        Assert.Equal("New group", read.Groups[1].Name);
        Assert.Equal([@"C:\p\b"], read.Groups[1].Paths); // a folder is in one group only
        Assert.Empty(GroupBook.FromJson("not json").Groups);
        Assert.Empty(GroupBook.FromJson(null).Groups);
        Assert.Empty(GroupBook.FromJson("""{"groups":5}""").Groups);
    }

    [Fact]
    public void TheWordsAndTheViews()
    {
        Assert.Equal("No folders", GroupText.FolderCount(0));
        Assert.Equal("1 folder", GroupText.FolderCount(1));
        Assert.Equal("3 folders", GroupText.FolderCount(3));
        Assert.Equal("New group with selection (3 items)", GroupText.NewGroupTitle(3));
        Assert.Equal("New group with selection", GroupText.NewGroupTitle(0));
        Assert.True(GroupViews.HidesHeldFolders("list"));
        Assert.True(GroupViews.HidesHeldFolders("icon"));
        Assert.False(GroupViews.HidesHeldFolders("column"));
        Assert.Equal("7 items, 3 groups", StatusText.Items(7, 3, shortForm: false, culture: System.Globalization.CultureInfo.InvariantCulture));
    }
}

public class GroupResolverTests
{
    private static GroupResolver.Probe Probe(string path, params string[] folders) =>
        folders.Contains(path, PathUtil.Comparer) ? GroupResolver.Probe.Folder : GroupResolver.Probe.Missing;

    [Fact]
    public void AFolderStillThereIsFound()
    {
        var r = GroupResolver.Resolve(new GroupFolder(@"C:\a", "1:x"), p => Probe(p, @"C:\a"), _ => "1:x", (_, _) => null, _ => false);
        Assert.Equal(new GroupFolderResolution.Found(@"C:\a", "1:x"), r);
    }

    [Fact]
    public void ARenamedFolderIsFoundByItsId()
    {
        var r = GroupResolver.Resolve(new GroupFolder(@"C:\a", "1:x"), p => Probe(p, @"C:\b"),
            p => p == @"C:\b" ? "1:x" : null, (_, _) => @"C:\b", _ => false);
        Assert.Equal(new GroupFolderResolution.Found(@"C:\b", "1:x"), r);
    }

    [Fact]
    public void AStrangerThatTookTheNameIsNotTheMember()
    {
        // ours moved to C:\b; a new folder (id 1:y) has the old name
        var moved = GroupResolver.Resolve(new GroupFolder(@"C:\a", "1:x"), p => Probe(p, @"C:\a", @"C:\b"),
            p => p == @"C:\a" ? "1:y" : "1:x", (_, _) => @"C:\b", _ => false);
        Assert.Equal(new GroupFolderResolution.Found(@"C:\b", "1:x"), moved);
        // ours is deleted; the stranger must not be taken for it
        var gone = GroupResolver.Resolve(new GroupFolder(@"C:\a", "1:x"), p => Probe(p, @"C:\a"), _ => "1:y", (_, _) => null, _ => false);
        Assert.Equal(GroupFolderResolution.GoneValue, gone);
    }

    [Fact]
    public void AFolderInTheRecycleBinIsGone()
    {
        var r = GroupResolver.Resolve(new GroupFolder(@"C:\a", "1:x"), p => Probe(p, @"C:\$Recycle.Bin\s\x"),
            _ => null, (_, _) => @"C:\$Recycle.Bin\s\x", p => p.Contains("$Recycle.Bin"));
        Assert.Equal(GroupFolderResolution.GoneValue, r);
    }

    [Fact]
    public void WithoutLastingIdsTheFolderStaysByPath()
    {
        var there = GroupResolver.Resolve(new GroupFolder(@"E:\a"), p => Probe(p, @"E:\a"), _ => null, (_, _) => null, _ => false);
        Assert.Equal(new GroupFolderResolution.Found(@"E:\a"), there);
        var missing = GroupResolver.Resolve(new GroupFolder(@"E:\a"), p => Probe(p, @"E:\"), _ => null, (_, _) => null, _ => false);
        Assert.Equal(GroupFolderResolution.GoneValue, missing); // the drive is there, the folder is not
    }

    [Fact]
    public void ADriveThatIsNotThereOrAnUnaskablePlaceWaits()
    {
        var offline = GroupResolver.Resolve(new GroupFolder(@"E:\a\b"), p => Probe(p), _ => null, (_, _) => null, _ => false);
        Assert.Equal(GroupFolderResolution.UnreachableValue, offline);
        var denied = GroupResolver.Resolve(new GroupFolder(@"C:\x\y"),
            p => p == @"C:\x" ? GroupResolver.Probe.Unknown : GroupResolver.Probe.Missing, _ => null, (_, _) => null, _ => false);
        Assert.Equal(GroupFolderResolution.UnreachableValue, denied);
    }

    [Fact]
    public void ALookUpKeysEachFolderAndNotesAMissingParent()
    {
        var group = new FolderGroup("g", "n", GroupColor.Blue, @"C:\p") { Folders = [new GroupFolder(@"C:\p\a")] };
        var lookup = GroupResolver.LookUp([group], p => Probe(p, @"C:\p\a", @"C:\p"), _ => null, (_, _) => null, _ => false);
        Assert.IsType<GroupFolderResolution.Found>(lookup.Folders[GroupBook.Key(@"C:\p\a")]);
        Assert.DoesNotContain(GroupBook.Key(@"C:\p"), lookup.MissingParents);
        var parentGone = GroupResolver.LookUp([group], p => Probe(p), _ => null, (_, _) => null, _ => false);
        Assert.Contains(GroupBook.Key(@"C:\p"), parentGone.MissingParents);
    }
}
