namespace SuperExplorer.Core.Tests;

public class SortingTests
{
    private static FileEntry Entry(string name, bool dir = false, long? size = null, double? modified = null, string? kind = null)
    {
        var entry = new FileEntry
        {
            Path = @"C:\t\" + name, Name = name, IsDirectory = dir, Size = dir ? null : size,
            Modified = modified is { } m ? DateTime.UnixEpoch.AddSeconds(m) : null,
        };
        return kind == null ? entry : entry with { Kind = kind };
    }

    private static List<string> Names(IEnumerable<FileEntry> entries) => entries.Select(e => e.Name).ToList();

    [Fact]
    public void NumbersCompareAsNumbers()
    {
        var list = new[] { "file10", "file2", "file1", "file20" }.Select(n => Entry(n));
        Assert.Equal(["file1", "file2", "file10", "file20"], Names(ExplorerOrder.Sorted(list)));
    }

    [Fact]
    public void LeadingZerosAndVeryLongNumbers()
    {
        var list = new[] { "a100000000000000000000000", "a99999999999999999999", "a007", "a7b", "a08" }.Select(n => Entry(n));
        var sorted = Names(ExplorerOrder.Sorted(list));
        Assert.True(sorted.IndexOf("a08") > sorted.IndexOf("a007"));
        Assert.Equal("a100000000000000000000000", sorted[^1]);
        Assert.Equal("a99999999999999999999", sorted[^2]);
    }

    [Fact]
    public void CaseAndAccentsAreIgnoredForPlacement()
    {
        var sorted = Names(ExplorerOrder.Sorted(new[] { "Zebra", "éclair", "apple", "Banana", "Éclat" }.Select(n => Entry(n))));
        Assert.Equal("apple", sorted[0]);
        Assert.Equal("Zebra", sorted[^1]);
        // "éclair" sits between Banana and Zebra, not after Zebra the way a byte compare would put it
        Assert.True(sorted.IndexOf("éclair") > sorted.IndexOf("Banana"));
        Assert.True(sorted.IndexOf("éclair") < sorted.IndexOf("Zebra"));
    }

    [Fact]
    public void FoldersComeFirstTheWayExplorerListsThem()
    {
        var list = new[] { Entry("b.txt"), Entry("Zed", dir: true), Entry("a.txt"), Entry("Alpha", dir: true) };
        Assert.Equal(["Alpha", "Zed", "a.txt", "b.txt"], Names(ExplorerOrder.Sorted(list)));
    }

    [Fact]
    public void ReversingTheNameColumnReversesTheWholeList()
    {
        var list = new[] { Entry("b.txt"), Entry("Zed", dir: true), Entry("a.txt"), Entry("Alpha", dir: true) };
        Assert.Equal(["b.txt", "a.txt", "Zed", "Alpha"], Names(ExplorerOrder.Sorted(list, new SortSpec(SortKey.Name, false))));
    }

    [Fact]
    public void FoldersCanBeMixedWithFilesAsOnTheMac()
    {
        var list = new[] { Entry("b.txt"), Entry("Alpha", dir: true), Entry("a.txt"), Entry("Zed", dir: true) };
        Assert.Equal(["a.txt", "Alpha", "b.txt", "Zed"], Names(ExplorerOrder.Sorted(list, foldersFirst: false)));
    }

    [Fact]
    public void DescendingReversesButTiesStayByName()
    {
        var list = new[] { Entry("b", size: 5), Entry("a", size: 5), Entry("c", size: 9) };
        Assert.Equal(["c", "a", "b"], Names(ExplorerOrder.Sorted(list, new SortSpec(SortKey.Size, false))));
    }

    [Fact]
    public void SizeSortsUnknownSizesFirstAscending()
    {
        var list = new[] { Entry("file", size: 10), Entry("Folder", dir: true), Entry("big", size: 1000) };
        Assert.Equal(["Folder", "file", "big"], Names(ExplorerOrder.Sorted(list, new SortSpec(SortKey.Size), foldersFirst: false)));
    }

    [Fact]
    public void DateSortUsesModificationTime()
    {
        var list = new[] { Entry("old", modified: 100), Entry("new", modified: 900), Entry("mid", modified: 500) };
        Assert.Equal(["new", "mid", "old"], Names(ExplorerOrder.Sorted(list, new SortSpec(SortKey.DateModified, false))));
    }

    [Fact]
    public void KindSortGroupsByKindThenName()
    {
        var list = new[] { Entry("z.pdf", kind: "PDF document"), Entry("a.txt", kind: "Plain text"), Entry("b.pdf", kind: "PDF document") };
        Assert.Equal(["b.pdf", "z.pdf", "a.txt"], Names(ExplorerOrder.Sorted(list, new SortSpec(SortKey.Kind))));
    }

    [Fact]
    public void TheNameComparerHandedInIsTheJudge()
    {
        // the app hands in the shell's StrCmpLogicalW; any comparer decides the name order
        var backwards = Comparer<string>.Create((a, b) => string.CompareOrdinal(b, a));
        Assert.Equal(["c", "b", "a"], Names(ExplorerOrder.Sorted(new[] { Entry("a"), Entry("c"), Entry("b") }, names: backwards)));
    }

    [Fact]
    public void FirstClickDirections()
    {
        Assert.True(SortSpec.FirstClick(SortKey.Name).Ascending);
        Assert.True(SortSpec.FirstClick(SortKey.Kind).Ascending);
        Assert.False(SortSpec.FirstClick(SortKey.DateModified).Ascending);
        Assert.False(SortSpec.FirstClick(SortKey.Size).Ascending);
        Assert.Equal(new SortSpec(SortKey.Name, true), SortSpec.Default);
    }

    [Fact]
    public void NamesThatDifferOnlyInCaseStillHaveOneOrder()
    {
        var c = NaturalNameComparer.Instance;
        Assert.NotEqual(0, c.Compare("readme", "README"));
        Assert.Equal(-c.Compare("readme", "README"), c.Compare("README", "readme"));
        Assert.Equal(0, c.Compare("same", "same"));
        Assert.True(c.Compare("1.txt", "a.txt") < 0);
        Assert.True(c.Compare("a", "a1") < 0);
        Assert.True(c.Compare("a01b", "a1") < 0); // the same number with more leading zeros first, as the shell has it
    }
}

public class FileEntryTests
{
    [Theory]
    [InlineData("Report.PDF", "pdf")]
    [InlineData("archive.tar.gz", "gz")]
    [InlineData("README", "")]
    [InlineData(".gitignore", "")]
    [InlineData("trailing.", "")]
    public void Extension(string name, string expected) => Assert.Equal(expected, Kinds.ExtensionOf(name));

    [Fact]
    public void KindFallsBackToExplorersWordsAndFoldersHaveNoExtension()
    {
        Assert.Equal("File folder", new FileEntry { Path = @"C:\t\Alpha.d", Name = "Alpha.d", IsDirectory = true }.Kind);
        Assert.Equal("", new FileEntry { Path = @"C:\t\Alpha.d", Name = "Alpha.d", IsDirectory = true }.Extension);
        Assert.Equal("XYZ File", new FileEntry { Path = @"C:\t\a.xyz", Name = "a.xyz" }.Kind);
        Assert.Equal("File", new FileEntry { Path = @"C:\t\README", Name = "README" }.Kind);
        Assert.Equal("Text Document", new FileEntry { Path = @"C:\t\a.txt", Name = "a.txt", Kind = "Text Document" }.Kind);
    }

    [Fact]
    public void HiddenIsTheAttributeNeverALeadingDot()
    {
        var dot = new FileEntry { Path = @"C:\t\.gitignore", Name = ".gitignore" };
        var hidden = new FileEntry { Path = @"C:\t\secret.txt", Name = "secret.txt", IsHidden = true };
        var system = new FileEntry { Path = @"C:\t\pagefile.sys", Name = "pagefile.sys", IsSystem = true };
        Assert.False(dot.IsHiddenFromList);
        Assert.True(hidden.IsHiddenFromList);
        Assert.True(system.IsHiddenFromList);
        var shown = EntryPipeline.Display([hidden, dot, system], showHidden: false, SortSpec.Default);
        Assert.Equal([".gitignore"], shown.Select(e => e.Name));
        Assert.Equal(3, EntryPipeline.Display([hidden, dot, system], showHidden: true, SortSpec.Default).Count);
    }
}
