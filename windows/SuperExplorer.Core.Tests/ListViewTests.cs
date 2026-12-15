namespace SuperExplorer.Core.Tests;

public class IndexRangesTests
{
    [Fact]
    public void RangesMergeAndSubtract()
    {
        var rows = IndexRanges.Of([new RowRange(5, 6), new RowRange(0, 2), new RowRange(3, 3), new RowRange(9, 8)]);
        Assert.Equal("0-3,5-6", rows.ToString());
        Assert.Equal(6, rows.Count);
        Assert.True(rows.Contains(5));
        Assert.False(rows.Contains(4));
        Assert.Equal("0,3,5-6", rows.Except(IndexRanges.Span(1, 2)).ToString());
        Assert.Equal("0-1,4,7", rows.SymmetricExcept(IndexRanges.Of([new RowRange(2, 7)])).ToString());
        Assert.True(IndexRanges.Rows(1, 0).SameAs(IndexRanges.Span(0, 1)));
        Assert.True(rows.Except(rows).IsEmpty);
    }
}

public class IndexRangesShiftTests
{
    [Fact]
    public void RowsThatComeAndGoMoveTheSelectionWithTheirItems()
    {
        var rows = IndexRanges.Of([new RowRange(2, 4), new RowRange(8, 8)]);
        Assert.Equal("3-5,9", rows.RowInserted(0).ToString());
        Assert.Equal("2,4-5,9", rows.RowInserted(3).ToString());
        Assert.Same(rows, rows.RowInserted(9));
        Assert.Equal("1-3,7", rows.RowRemoved(0).ToString());
        Assert.Equal("2-3,7", rows.RowRemoved(3).ToString());
        Assert.Equal("2-4", rows.RowRemoved(8).ToString());
        Assert.Equal("2-7", IndexRanges.Of([new RowRange(2, 4), new RowRange(6, 8)]).RowRemoved(5).ToString());
    }
}

public class RowSelectionTests
{
    [Theory]
    [InlineData(MarqueeMode.Replace, "2-4")]
    [InlineData(MarqueeMode.Add, "0-4")]
    [InlineData(MarqueeMode.Toggle, "0-1,3-4")]
    public void ARectangleReplacesAddsOrToggles(MarqueeMode mode, string expected) =>
        Assert.Equal(expected, RowSelection.Merged(IndexRanges.Span(0, 2), IndexRanges.Span(2, 4), mode).ToString());

    [Fact]
    public void ARectangleTouchesTheRowsItCrosses()
    {
        Assert.Equal("1-2", RowSelection.Rows(30, 60, 28, 10).ToString());
        Assert.Equal("1-2", RowSelection.Rows(60, 30, 28, 10).ToString());
        Assert.Equal("0", RowSelection.Rows(-50, 28 - 0.5, 28, 10).ToString());
        Assert.True(RowSelection.Rows(300, 400, 28, 10).IsEmpty);
        Assert.True(RowSelection.Rows(-40, -1, 28, 10).IsEmpty);
        Assert.True(RowSelection.Rows(0, 10, 28, 0).IsEmpty);
        Assert.Equal("9", RowSelection.Rows(270, 5000, 28, 10).ToString());
    }

    [Fact]
    public void TheAnchorStaysWithAShiftRangeAndMovesWithACtrlClick()
    {
        var one = IndexRanges.Rows(3);
        Assert.Equal(3, RowSelection.Anchor(IndexRanges.Empty, one, null, false));
        Assert.Equal(3, RowSelection.Anchor(one, IndexRanges.Span(1, 3), 3, true));
        Assert.Equal(7, RowSelection.Anchor(one, IndexRanges.Rows(3, 7), 3, false));
        Assert.Equal(1, RowSelection.Anchor(one, IndexRanges.Span(1, 2), 3, true));
        Assert.Null(RowSelection.Anchor(one, IndexRanges.Empty, 3, false));
    }
}

public class ListColumnsTests
{
    [Fact]
    public void TheNameStaysFirstAndCannotBeHidden()
    {
        var layout = ListColumnLayout.Default;
        Assert.Equal([ListColumnId.Name, ListColumnId.Date, ListColumnId.Kind, ListColumnId.Size], layout.Visible);
        Assert.Same(layout, layout.WithVisible(false, ListColumnId.Name));
        Assert.Same(layout, layout.MovedVisible(ListColumnId.Name, 2));
        Assert.Equal(ListColumnId.Name, layout.MovedVisible(ListColumnId.Size, 0).Visible[0]);
    }

    [Fact]
    public void MovingACoumnKeepsTheHiddenOnesInTheirPlace()
    {
        var moved = ListColumnLayout.Default.MovedVisible(ListColumnId.Size, 1);
        Assert.Equal([ListColumnId.Name, ListColumnId.Size, ListColumnId.Date, ListColumnId.Kind], moved.Visible);
        var shown = moved.WithVisible(true, ListColumnId.Created);
        Assert.Equal(5, shown.Visible.Count);
        Assert.Equal(ListColumnId.Name, shown.Visible[0]);
    }

    [Fact]
    public void WidthsAreKeptWithinTheColumnsMinimum()
    {
        var layout = ListColumnLayout.Default.WithWidth(1, ListColumnId.Size);
        Assert.Equal(ListColumnId.Size.MinWidth(), layout.Width(ListColumnId.Size));
        Assert.Equal(ListColumns.MaxWidth, layout.WithWidth(1e9, ListColumnId.Name).Width(ListColumnId.Name));
        Assert.Equal(ListColumnLayout.Default, ListColumnLayout.Default.WithWidth(90, ListColumnId.Size));
    }

    [Fact]
    public void TheColumnsThatCanBeHiddenAreTheMenusLines() =>
        Assert.Equal(ListColumns.All.Where(c => c.CanHide() && c != ListColumnId.Folder).OrderBy(c => c), ListColumns.HeaderMenu.OrderBy(c => c));
}

public class ListViewSettingsTests
{
    private static readonly SortSpec BySize = new(SortKey.Size, false);

    [Fact]
    public void AFolderRemembersItsChoiceAndANewOneStartsWithTheLast()
    {
        var settings = new ListViewSettings();
        Assert.Equal(SortSpec.Default, settings.SortFor(@"C:\a"));
        settings.Remember(BySize, @"C:\a");
        var columns = ListColumnLayout.Default.WithVisible(false, ListColumnId.Kind);
        settings.Remember(columns, @"C:\b");

        Assert.Equal(BySize, settings.SortFor(@"C:\A\")); // case and a trailing separator do not matter
        Assert.Equal(BySize, settings.SortFor(@"C:\never"));
        Assert.Equal(columns, settings.ColumnsFor(@"C:\never"));

        settings.Remember(SortSpec.Default, @"C:\c");
        Assert.Equal(BySize, settings.SortFor(@"C:\a"));
        Assert.Equal(SortSpec.Default, settings.SortFor(@"C:\never"));
    }

    [Fact]
    public void ItSurvivesTheFileAndForgivesADamagedOne()
    {
        var settings = new ListViewSettings();
        settings.Remember(BySize, @"C:\a");
        settings.Remember(ListColumnLayout.Default.WithWidth(500, ListColumnId.Name).MovedVisible(ListColumnId.Size, 1), @"C:\a");
        var back = ListViewSettings.FromJson(settings.ToJson());
        Assert.Equal(BySize, back.SortFor(@"C:\a"));
        Assert.Equal(settings.ColumnsFor(@"C:\a"), back.ColumnsFor(@"C:\a"));

        Assert.Equal(SortSpec.Default, ListViewSettings.FromJson("{nonsense").SortFor(@"C:\a"));
        Assert.Equal(SortSpec.Default, ListViewSettings.FromJson("[1]").SortFor(@"C:\a"));
        var odd = ListViewSettings.FromJson(
            """{"folders":{"C:\\a":{"sort":{"key":"Colour"},"columns":{"order":["tags","size"],"widths":{"size":"wide"}}},"C:\\b":7}}""");
        Assert.Equal(SortSpec.Default, odd.SortFor(@"C:\a"));
        Assert.Equal(ListColumnId.Size, odd.ColumnsFor(@"C:\a").Order[1]);
    }

    [Fact]
    public void ARenamedFolderTakesItsChoicesAlong()
    {
        var settings = new ListViewSettings();
        settings.Remember(BySize, @"C:\a\b");
        settings.Remember(BySize, @"C:\ab");
        settings.Remember(SortSpec.Default, @"C:\x");
        settings.Rebase(@"C:\a", @"C:\z");
        Assert.True(settings.Folders.ContainsKey(@"C:\z\b"));
        Assert.True(settings.Folders.ContainsKey(@"C:\ab"));
        Assert.False(settings.Folders.ContainsKey(@"C:\a\b"));
    }

    [Fact]
    public void TheOldestFoldersGoWhenThereAreTooMany()
    {
        var settings = new ListViewSettings();
        for (var i = 0; i <= ListViewSettings.Capacity; i++) settings.Remember(BySize, @"C:\f" + i);
        Assert.True(settings.Folders.Count <= ListViewSettings.Capacity);
        Assert.False(settings.Folders.ContainsKey(@"C:\f0"));
        Assert.True(settings.Folders.ContainsKey(@"C:\f" + ListViewSettings.Capacity));
    }

    [Fact]
    public void TheFileIsWrittenAndReadAgain()
    {
        var folder = Directory.CreateTempSubdirectory("se-listsettings-").FullName;
        try
        {
            var file = new ListViewSettingsFile(folder);
            file.Settings.Remember(BySize, @"C:\a");
            file.Save();
            file.Flush();
            Assert.Equal(BySize, new ListViewSettingsFile(folder).Settings.SortFor(@"C:\a"));
        }
        finally { Directory.Delete(folder, true); }
    }
}

public class ListDiffTests
{
    private static FileEntry Entry(string name, long size = 1) => new() { Path = @"C:\t\" + name, Name = name, Size = size };

    private static List<FileEntry> Entries(params string[] names) => names.Select(n => Entry(n)).ToList();

    /// <summary>What a view does with a diff.</summary>
    private static List<FileEntry> Applied(List<FileEntry> old, List<FileEntry> now, ListDiff diff)
    {
        var rows = old.ToList();
        for (var i = diff.Removed.Count - 1; i >= 0; i--) rows.RemoveAt(diff.Removed[i]);
        foreach (var i in diff.Inserted) rows.Insert(i, now[i]);
        foreach (var i in diff.Changed) rows[i] = now[i];
        return rows;
    }

    [Fact]
    public void OneNewAndOneGoneAndOneChanged()
    {
        var old = Entries("a", "b", "c", "d");
        var now = new List<FileEntry> { Entry("a"), Entry("aa"), Entry("c", 9), Entry("d") };
        var diff = ListDiff.Between(old, now)!;
        Assert.Equal([1], diff.Removed);
        Assert.Equal([1], diff.Inserted);
        Assert.Equal([2], diff.Changed);
        Assert.True(ListDiff.Between(old, Entries("a", "b", "c", "d"))!.IsEmpty);
    }

    [Fact]
    public void ApplyingTheDiffAlwaysGivesTheNewList()
    {
        var random = new Random(7);
        for (var round = 0; round < 500; round++)
        {
            var old = Enumerable.Range(0, random.Next(0, 30)).Select(i => Entry("f" + i)).ToList();
            var now = old.Where(_ => random.Next(5) > 0).Select(e => random.Next(6) == 0 ? e with { Size = 5 } : e).ToList();
            for (var i = random.Next(0, 6); i > 0; i--) now.Insert(random.Next(now.Count + 1), Entry("n" + round + "-" + i));
            if (random.Next(3) == 0 && now.Count > 1) (now[0], now[^1]) = (now[^1], now[0]);
            var diff = ListDiff.Between(old, now);
            Assert.NotNull(diff);
            Assert.Equal(now, Applied(old, now, diff));
        }
    }

    [Fact]
    public void ChangesFarApartInABigFolderAreSmallAndAReorderStartsOver()
    {
        var old = Enumerable.Range(0, 20_000).Select(i => Entry($"f{i:00000}")).ToList();
        var now = old.ToList();
        now.RemoveAt(19_000);
        now.Insert(5, Entry("new"));
        var diff = ListDiff.Between(old, now)!;
        Assert.Single(diff.Removed);
        Assert.Single(diff.Inserted);
        now = old.ToList();
        now.Reverse();
        Assert.Null(ListDiff.Between(old, now));
    }

    [Fact]
    public void ColumnFitKeepsTheLongest() =>
        Assert.Equal(["cccc", "bbb"], ColumnFit.Widest(["a", "bbb", "cccc", "dd"], 2));
}

public class FastOrderTests
{
    private static readonly string[] Pieces =
        ["a", "B", "z", "0", "1", "00", "10", "2", " ", "-", "'", "_", ".", "(", ")", "~", "+", "é", "Å", "ß", "ø", "写"];

    private static List<FileEntry> Random(int count, int seed)
    {
        var random = new Random(seed);
        return Enumerable.Range(0, count).Select(i =>
        {
            var name = string.Concat(Enumerable.Range(0, random.Next(1, 7)).Select(_ => Pieces[random.Next(Pieces.Length)]));
            var folder = random.Next(10) == 0;
            return new FileEntry
            {
                Path = $@"C:\t\{i}\{name}", Name = name, IsDirectory = folder, Size = folder ? null : random.Next(20),
                Modified = DateTime.UnixEpoch.AddSeconds(random.Next(50)), Created = DateTime.UnixEpoch.AddSeconds(random.Next(50)),
                Kind = "Kind " + random.Next(4),
            };
        }).ToList();
    }

    /// <summary>The fast pass is only a head start: from the threshold up the result is exactly the comparison's order.</summary>
    [Fact]
    public void ABigFolderIsSortedExactlyAsASmallOne()
    {
        var entries = Random(FastOrder.Threshold + 500, 11);
        foreach (var key in Enum.GetValues<SortKey>())
            foreach (var ascending in new[] { true, false })
            {
                var spec = new SortSpec(key, ascending);
                var sorted = ExplorerOrder.Sorted(entries, spec);
                // every neighbour is in order, by the rules alone (the small path sorts any two of them)
                for (var i = 1; i < sorted.Count; i += 7)
                {
                    var pair = ExplorerOrder.Sorted([sorted[i], sorted[i - 1]], spec);
                    Assert.Same(sorted[i - 1], pair[0]);
                }
                Assert.Equal(entries.Count, sorted.Distinct().Count());
            }
    }

    [Fact]
    public void RefineSortsAnything()
    {
        var random = new Random(3);
        for (var round = 0; round < 200; round++)
        {
            var list = Enumerable.Range(0, random.Next(0, 300)).Select(_ => random.Next(40)).ToList();
            if (round % 3 == 0) list.Sort();
            var expected = list.Order().ToList();
            FastOrder.Refine(list, (a, b) => a.CompareTo(b));
            Assert.Equal(expected, list);
        }
    }
}
