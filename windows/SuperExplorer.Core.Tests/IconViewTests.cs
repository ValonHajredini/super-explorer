using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

public class IconGridTests
{
    [Fact]
    public void IconSizeStaysInRange()
    {
        Assert.Equal(32, new IconGridMetrics(5).IconSize);
        Assert.Equal(256, new IconGridMetrics(4000).IconSize);
        Assert.Equal(100, new IconGridMetrics(100.4).IconSize);
        Assert.Equal(64, new IconGridMetrics(double.NaN).IconSize);
        Assert.Equal(256, IconViewSettings.FromJson("{\"IconSize\":9999}").IconSize);
        Assert.Equal(64, IconViewSettings.FromJson("nonsense").IconSize);
        Assert.Equal(128, IconViewSettings.FromJson(new IconViewSettings(128).ToJson()).IconSize);
    }

    [Fact]
    public void ACellGrowsWithTheIconButIsNeverNarrowerThanAName()
    {
        var small = new IconGridMetrics(32);
        var big = new IconGridMetrics(128);
        Assert.Equal(IconGridMetrics.MinimumCellWidth, small.CellWidth);
        Assert.Equal(156, big.CellWidth);
        Assert.Equal(96, big.CellHeight - small.CellHeight);
        Assert.Equal(3, new IconGridMetrics(64).Columns(300));
        Assert.Equal(1, new IconGridMetrics(64).Columns(10));
    }

    // 10 tiles, 4 to a row:  0 1 2 3 / 4 5 6 7 / 8 9
    [Theory]
    [InlineData(5, GridDirection.Right, 6)]
    [InlineData(5, GridDirection.Left, 4)]
    [InlineData(5, GridDirection.Down, 9)]
    [InlineData(5, GridDirection.Up, 1)]
    [InlineData(3, GridDirection.Right, 4)]
    [InlineData(0, GridDirection.Left, 0)]
    [InlineData(2, GridDirection.Up, 2)]
    [InlineData(9, GridDirection.Right, 9)]
    [InlineData(9, GridDirection.Down, 9)]
    [InlineData(7, GridDirection.Down, 9)]
    [InlineData(99, GridDirection.Left, 8)]
    public void ArrowsMoveByTileAndByRow(int from, GridDirection direction, int to) =>
        Assert.Equal(to, GridSelection.Move(from, direction, 10, 4));

    // cells 100 x 136; at 64 the icon is at x 18..82, y 10..74 and the name at x 10..90, y 78..110
    private static readonly IconGridMetrics Metrics = new(64);

    private static string Hits(double x1, double y1, double x2, double y2, int count = 10, int columns = 4) =>
        Metrics.Hits(GridRect.Between(x1, y1, x2, y2), count, columns).ToString();

    [Fact]
    public void ARectangleTakesTheFilesItTouchesNotTheirMargins()
    {
        Assert.Equal("0", Hits(0, 0, 20, 12));
        Assert.Equal("", Hits(0, 0, 3, 200));          // only the left margin
        Assert.Equal("", Hits(0, 112, 380, 130));      // under the names
        Assert.Equal("0-1", Hits(20, 20, 120, 20));    // dragged straight: a line
        Assert.Equal("1-2,5-6", Hits(120, 40, 260, 180));
        Assert.Equal("0-9", Hits(-50, -50, 1000, 1000));
        Assert.Equal("", Hits(200, 270, 390, 370));    // the empty end of the last row
        Assert.Equal("", Hits(0, 2000, 10, 3000));
        Assert.Equal("", Hits(0, 0, 100, 100, count: 0));
    }

    [Fact]
    public void ARectangleDeepInABigFolderIsJustAsCheap()
    {
        var y = 2000 * Metrics.CellHeight;
        var hits = Metrics.Hits(GridRect.Between(0, y + 10, 400, y + 10), 100_000, 4);
        Assert.Equal("8000-8003", hits.ToString());
    }
}

public class NameFittingTests
{
    private static int TenToALine(string text) =>
        Math.Max(1, (int)Math.Ceiling(new System.Globalization.StringInfo(text).LengthInTextElements / 10.0));

    [Fact]
    public void ANameThatFitsIsNotTouched()
    {
        Assert.Equal("notes.md", NameFitting.Fit("notes.md", 2, TenToALine));
        Assert.Equal(new string('a', 20), NameFitting.Fit(new string('a', 20), 2, TenToALine));
    }

    [Fact]
    public void ALongNameKeepsItsStartAndEnd() =>
        Assert.Equal("Screenshot…14.07.png", NameFitting.Fit("Screenshot 2026-12-11 at 10.14.07.png", 2, TenToALine));

    [Fact]
    public void NothingFitsInNoLines() => Assert.Equal("…", NameFitting.Fit("abcdef", 0, _ => 1));

    [Fact]
    public void WholeCharactersStayWhole()
    {
        var family = "👨‍👩‍👧‍👦";
        var shown = NameFitting.Fit(string.Concat(Enumerable.Repeat(family, 30)), 2, TenToALine);
        Assert.Equal(20, new System.Globalization.StringInfo(shown).LengthInTextElements);
        Assert.Equal("", shown.Replace(family, "").Replace("…", ""));
    }
}

public class ThumbnailRuleTests
{
    private static FileEntry Entry(long? size = 10, bool directory = false, LinkKind link = LinkKind.None) =>
        new() { Path = @"C:\x\a.png", Name = "a.png", Size = size, IsDirectory = directory, Link = link, Modified = DateTime.UnixEpoch };

    [Fact]
    public void SizesComeInBuckets()
    {
        Assert.Equal(32, ThumbnailSizing.Bucket(20));
        Assert.Equal(64, ThumbnailSizing.Bucket(64));
        Assert.Equal(96, ThumbnailSizing.Bucket(65));
        Assert.Equal(256, ThumbnailSizing.Bucket(900));
    }

    [Fact]
    public void OnlyFilesWithContentAreAskedAbout()
    {
        Assert.True(ThumbnailPolicy.WantsThumbnail(Entry()));
        Assert.False(ThumbnailPolicy.WantsThumbnail(Entry(directory: true)));
        Assert.False(ThumbnailPolicy.WantsThumbnail(Entry(size: 0)));
        Assert.False(ThumbnailPolicy.WantsThumbnail(Entry(link: LinkKind.Shortcut)));
    }

    [Fact]
    public void AChangedFileGetsAnotherKey()
    {
        var a = ThumbnailKey.For(Entry(), 64);
        Assert.Equal(a, ThumbnailKey.For(Entry(), 64));
        Assert.NotEqual(a, ThumbnailKey.For(Entry(size: 11), 64));
        Assert.NotEqual(a, ThumbnailKey.For(Entry() with { Modified = DateTime.UnixEpoch.AddSeconds(1) }, 64));
        Assert.NotEqual(a, ThumbnailKey.For(Entry(), 96));
    }

    [Fact]
    public void TheCacheHoldsNoMoreThanItsBytes()
    {
        var cache = new ByteLimitedCache<int, string>(100);
        cache.Set(1, "a", 40);
        cache.Set(2, "b", 40);
        Assert.True(cache.TryGet(1, out _)); // 2 is now the oldest
        cache.Set(3, "c", 40);
        Assert.False(cache.TryGet(2, out _));
        Assert.True(cache.TryGet(1, out _));
        cache.Set(4, "too big", 101);
        Assert.False(cache.TryGet(4, out _));
        cache.Set(1, "a2", 10);
        Assert.Equal(50, cache.Bytes);
        Assert.Equal(2, cache.Count);
    }
}

public class LifoQueueTests
{
    [Fact]
    public async Task NeverMoreThanItsWorkersAndTheNewestGoesFirst()
    {
        using var queue = new LifoQueue(1, "test");
        using var block = new ManualResetEventSlim();
        using var running = new ManualResetEventSlim();
        var order = new List<int>();
        var first = queue.Run(() => { running.Set(); block.Wait(); return 0; });
        Assert.True(running.Wait(5000));
        var rest = Enumerable.Range(1, 3).Select(i => queue.Run(() => { lock (order) order.Add(i); return i; })).ToList();
        Assert.Equal(3, queue.WaitingCount);
        block.Set();
        await Task.WhenAll(rest.Append(first));
        Assert.Equal([3, 2, 1], order);
        Assert.Equal(1, queue.PeakRunning);
    }

    [Fact]
    public async Task ACancelledJobThatWaitsNeverRuns()
    {
        using var queue = new LifoQueue(1, "test");
        using var block = new ManualResetEventSlim();
        using var running = new ManualResetEventSlim();
        var first = queue.Run(() => { running.Set(); block.Wait(); return 0; });
        Assert.True(running.Wait(5000));
        var ran = false;
        using var cancel = new CancellationTokenSource();
        var waiting = queue.Run(() => ran = true, cancel.Token);
        cancel.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => waiting);
        Assert.Equal(0, queue.WaitingCount);
        block.Set();
        await first;
        await queue.Run(() => 0);
        Assert.False(ran);
    }

    [Fact]
    public async Task SeveralWorkersRunAtOnceButNoMore()
    {
        using var queue = new LifoQueue(3, "test");
        await Task.WhenAll(Enumerable.Range(0, 30).Select(_ => queue.Run(() => { Thread.Sleep(10); return 0; })));
        Assert.InRange(queue.PeakRunning, 2, 3);
    }

    [Fact]
    public async Task AFailedJobFailsItsOwnTaskOnly()
    {
        using var queue = new LifoQueue(1, "test");
        await Assert.ThrowsAsync<InvalidOperationException>(() => queue.Run<int>(() => throw new InvalidOperationException()));
        Assert.Equal(1, await queue.Run(() => 1));
    }
}

public class FolderViewTests
{
    [Fact]
    public void RemembersPerFolderWithoutRegardToCaseAndSurvivesTheFile()
    {
        var memory = new FolderViewMemory();
        memory.Remember("icon", @"C:\Pictures");
        memory.Remember("list", @"C:\Music");
        var back = FolderViewMemory.FromJson(memory.ToJson());
        Assert.Equal("icon", back.ModeFor(@"c:\pictures\"));
        Assert.Equal("list", back.ModeFor(@"C:\Music"));
        Assert.Null(back.ModeFor(@"C:\Other"));
        Assert.Equal(0, FolderViewMemory.FromJson("{broken").Count);
    }

    [Fact]
    public void TheOldestGoFirst()
    {
        var memory = new FolderViewMemory();
        for (var i = 0; i <= FolderViewMemory.Capacity; i++) memory.Remember("icon", $@"C:\f{i}");
        Assert.Equal(FolderViewMemory.Capacity, memory.Count);
        Assert.Null(memory.ModeFor(@"C:\f0"));
        Assert.NotNull(memory.ModeFor(@"C:\f1"));
    }

    [Fact]
    public void ArrivingShowsTheFoldersViewAndChoosingOneRemembersIt()
    {
        var memory = new FolderViewMemory();
        var tracker = new FolderViewTracker(memory);
        var pane = PaneId.New();
        Assert.Equal("list", tracker.Changed(pane, @"C:\a", "list", out var saved));
        Assert.False(saved);
        Assert.Equal("icon", tracker.Changed(pane, @"C:\a", "icon", out saved)); // chosen here
        Assert.True(saved);
        Assert.Equal("icon", tracker.Changed(pane, @"C:\b", "icon", out saved)); // nobody chose for b: it keeps what the pane has
        Assert.False(saved);
        Assert.Equal("list", tracker.Changed(pane, @"C:\b", "list", out _));     // chosen for b
        Assert.Equal("icon", tracker.Changed(pane, @"C:\a", "list", out saved)); // back in a
        Assert.False(saved);
        Assert.Equal("list", tracker.Changed(pane, @"C:\b", "icon", out _));
    }
}

public class FolderItemCounterTests
{
    [Fact]
    public void HiddenFilesDoNotCountAndAGoneFolderHasNoCount()
    {
        var root = Path.Combine(Path.GetTempPath(), "se-count-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            Directory.CreateDirectory(Path.Combine(root, "sub"));
            File.WriteAllText(Path.Combine(root, "a.txt"), "a");
            File.WriteAllText(Path.Combine(root, ".dot"), "a"); // a dot is nothing special on Windows
            File.WriteAllText(Path.Combine(root, "h.txt"), "a");
            File.SetAttributes(Path.Combine(root, "h.txt"), FileAttributes.Hidden);
            Assert.Equal(3, FolderItemCounter.Count(root));
            Assert.Equal(0, FolderItemCounter.Count(Path.Combine(root, "sub")));
            Assert.Null(FolderItemCounter.Count(Path.Combine(root, "nothing")));
        }
        finally
        {
            if (File.Exists(Path.Combine(root, "h.txt"))) File.SetAttributes(Path.Combine(root, "h.txt"), FileAttributes.Normal);
            Directory.Delete(root, true);
        }
    }
}
