namespace SuperExplorer.Core.Tests;

public sealed class BatchRenameTests
{
    private static BatchSource Src(string name, bool folder = false) =>
        new(PathUtil.Combine(@"C:\p", name), folder, new DateTime(2026, 12, 11, 8, 49, 0, DateTimeKind.Local).ToUniversalTime());

    private static readonly IReadOnlyDictionary<string, IReadOnlyList<string>> Nothing = new Dictionary<string, IReadOnlyList<string>>();

    private static IReadOnlyList<string> Names(BatchSettings s, params BatchSource[] sources) => BatchRename.NewNames(sources, s);

    [Fact]
    public void ReplaceTextWorksOnTheBaseNameAndKeepsTheExtension()
    {
        var s = new BatchSettings { Find = "IMG", ReplaceWith = "Photo" };
        Assert.Equal(["Photo_1.jpg", "Photo_2.tar.gz", "Photo folder", "x.IMG"],
            Names(s, Src("IMG_1.jpg"), Src("IMG_2.tar.gz"), Src("IMG folder", true), Src("x.IMG")));
        // case-sensitive; a blank find changes nothing
        Assert.Equal(["img_1.jpg"], Names(s, Src("img_1.jpg")));
        Assert.Equal(["a.txt"], Names(new BatchSettings { Find = "" }, Src("a.txt")));
        // Unicode forms meet: "ü" typed composed finds "u" + combining diaeresis
        Assert.Equal(["Xber.txt"], Names(new BatchSettings { Find = "ü", ReplaceWith = "X" }, Src("u\u0308ber.txt")));
    }

    [Fact]
    public void AddTextGoesBeforeOrAfterTheBaseName()
    {
        Assert.Equal(["a - old.txt", "d - old"], Names(new BatchSettings { Mode = BatchMode.Add, AddText = " - old" }, Src("a.txt"), Src("d", true)));
        Assert.Equal(["new a.txt"], Names(new BatchSettings { Mode = BatchMode.Add, AddText = "new ", AddPosition = BatchPosition.Before }, Src("a.txt")));
    }

    [Fact]
    public void FormatNumbersTheSeries()
    {
        var items = new[] { Src("a.jpg"), Src("b.jpg"), Src("c.png") };
        Assert.Equal(["Photo 1.jpg", "Photo 2.jpg", "Photo 3.png"], Names(new BatchSettings { Mode = BatchMode.Format, CustomName = "Photo" }, items));
        Assert.Equal(["Photo 08.jpg", "Photo 09.jpg", "Photo 10.png"],
            Names(new BatchSettings { Mode = BatchMode.Format, Format = BatchFormat.Counter, CustomName = "Photo", Start = "8" }, items));
        Assert.Equal(["1 Photo.jpg"], Names(new BatchSettings { Mode = BatchMode.Format, CustomName = "Photo", FormatPosition = BatchPosition.Before }, Src("a.jpg")));
        Assert.Equal(["2026-12-11 08.49.00.jpg"], Names(new BatchSettings { Mode = BatchMode.Format, Format = BatchFormat.Date }, Src("a.jpg")));
        Assert.Equal(1, BatchRename.StartNumber("nonsense"));
        Assert.Equal(0, BatchRename.StartNumber(" 0 "));
        Assert.Equal(1, BatchRename.StartNumber("-4"));
    }

    [Fact]
    public void ProblemsAreFlaggedPerItem()
    {
        var items = new[] { Src("a.txt"), Src("b.txt"), Src("c.txt") };
        var existing = new Dictionary<string, IReadOnlyList<string>> { [@"C:\p"] = ["a.txt", "b.txt", "c.txt", "taken.txt", "z.txt"] };

        // the same name for two items
        var same = BatchRename.Preview(items, new BatchSettings { Find = "b", ReplaceWith = "a" }, existing);
        Assert.Equal(BatchProblemKind.Duplicate, same[0].Problem!.Kind);
        Assert.Equal(BatchProblemKind.Duplicate, same[1].Problem!.Kind);
        // a name something else in the folder has
        var taken = BatchRename.Preview(items, new BatchSettings { Find = "a", ReplaceWith = "taken" }, existing);
        Assert.Equal(BatchProblemKind.Taken, taken[0].Problem!.Kind);
        Assert.Contains("already exists", taken[0].Problem!.Message);
        Assert.False(BatchRename.Summary(taken).CanRename);
        // another item of the batch holds the name now, and is renamed itself: that is no conflict (a shifted series)
        var shift = BatchRename.Preview([Src("p1.txt"), Src("p2.txt")], new BatchSettings { Mode = BatchMode.Format, CustomName = "p", Start = "2" },
            new Dictionary<string, IReadOnlyList<string>> { [@"C:\p"] = ["p1.txt", "p2.txt"] });
        Assert.All(shift, p => Assert.Null(p.Problem));
        // illegal and empty names
        var bad = BatchRename.Preview(items, new BatchSettings { Find = "a", ReplaceWith = "x?" }, existing);
        Assert.Equal(BatchProblemKind.Invalid, bad[0].Problem!.Kind);
        var empty = BatchRename.Preview([Src("a.txt")], new BatchSettings { Find = "a", ReplaceWith = "" }, Nothing);
        Assert.Equal(NameProblem.Empty, empty[0].Problem!.Name);
        Assert.Equal("The name can’t be empty.", empty[0].Problem!.Message);
        // case-only differences count as the same name on NTFS
        var caseTaken = BatchRename.Preview([Src("a.txt")], new BatchSettings { Find = "a", ReplaceWith = "Z" },
            new Dictionary<string, IReadOnlyList<string>> { [@"C:\p"] = ["a.txt", "z.txt"] });
        Assert.Equal(BatchProblemKind.Taken, caseTaken[0].Problem!.Kind);
    }

    [Fact]
    public void OnlyChangedItemsAreRenamedAndNothingChangedCannotBePressed()
    {
        var previews = BatchRename.Preview([Src("a.txt"), Src("b.txt")], new BatchSettings { Find = "a", ReplaceWith = "z" }, Nothing);
        Assert.Equal(1, BatchRename.Summary(previews).Changes);
        Assert.True(BatchRename.Summary(previews).CanRename);
        Assert.Equal([new RenamePair(@"C:\p\a.txt", @"C:\p\z.txt")], BatchRename.Pairs(previews));
        var none = BatchRename.Preview([Src("a.txt")], new BatchSettings { Find = "q", ReplaceWith = "z" }, Nothing);
        Assert.False(BatchRename.Summary(none).CanRename);
    }

    [Fact]
    public void AFolderCannotBeRenamedTogetherWithAnItemInsideIt()
    {
        Assert.True(BatchRename.CanRenameTogether([@"C:\p\a", @"C:\p\b"]));
        Assert.False(BatchRename.CanRenameTogether([@"C:\p\a", @"C:\p\a\inner.txt"]));
    }
}
