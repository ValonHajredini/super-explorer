namespace SuperExplorer.Core.Tests;

public class SearchFilterTests
{
    private static FileEntry File(string name, long size = 10, DateTime? modified = null) =>
        new() { Path = @"C:\x\" + name, Name = name, Size = size, Modified = modified ?? new DateTime(2026, 6, 15, 12, 0, 0, DateTimeKind.Utc) };

    private static FileEntry Folder(string name, DateTime? modified = null) =>
        new() { Path = @"C:\x\" + name, Name = name, IsDirectory = true, Modified = modified ?? new DateTime(2026, 6, 15, 12, 0, 0, DateTimeKind.Utc) };

    private static readonly DateTime Now = new(2026, 6, 15, 12, 0, 0, DateTimeKind.Utc);

    [Theory]
    [InlineData("photo.JPG", SearchKind.Image)]
    [InlineData("report.pdf", SearchKind.Pdf)]
    [InlineData("notes.txt", SearchKind.Document)]
    [InlineData("Program.cs", SearchKind.Code)]
    [InlineData("backup.zip", SearchKind.Archive)]
    [InlineData("song.flac", SearchKind.Audio)]
    [InlineData("clip.mkv", SearchKind.Video)]
    public void AKindIsByExtension(string name, SearchKind kind)
    {
        Assert.Equal(kind, SearchKinds.FamilyOf(File(name)));
        foreach (var other in Enum.GetValues<SearchKind>().Where(k => k != kind)) Assert.False(other.Matches(File(name)));
    }

    [Fact]
    public void AFolderIsAFolderAndNothingElse()
    {
        Assert.Equal(SearchKind.Folder, SearchKinds.FamilyOf(Folder("pictures.png")));
        Assert.False(SearchKind.Image.Matches(Folder("pictures.png")));
        Assert.Null(SearchKinds.FamilyOf(File("setup.exe")));
        Assert.Null(SearchKinds.FamilyOf(File("README")));
    }

    [Fact]
    public void TodayStartsAtLocalMidnight()
    {
        var zone = TimeZoneInfo.CreateCustomTimeZone("plus2", TimeSpan.FromHours(2), "plus2", "plus2");
        var now = new DateTime(2026, 6, 15, 10, 0, 0, DateTimeKind.Utc); // 12:00 local
        var range = SearchDateRange.Today;
        Assert.True(range.Contains(new DateTime(2026, 6, 14, 22, 0, 0, DateTimeKind.Utc), now, zone));  // 00:00 local, today
        Assert.False(range.Contains(new DateTime(2026, 6, 14, 21, 59, 0, DateTimeKind.Utc), now, zone)); // 23:59 yesterday
    }

    [Fact]
    public void TheLastNDaysRollFromNow()
    {
        Assert.True(SearchDateRange.Last7Days.Contains(Now.AddDays(-6.9), Now));
        Assert.False(SearchDateRange.Last7Days.Contains(Now.AddDays(-7.1), Now));
        Assert.True(SearchDateRange.Last30Days.Contains(Now.AddDays(-29), Now));
        Assert.False(SearchDateRange.Last30Days.Contains(Now.AddDays(-31), Now));
    }

    [Fact]
    public void ThisYearStartsOnTheFirstOfJanuary()
    {
        var utc = TimeZoneInfo.Utc;
        Assert.True(SearchDateRange.ThisYear.Contains(new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc), Now, utc));
        Assert.False(SearchDateRange.ThisYear.Contains(new DateTime(2025, 12, 31, 23, 59, 0, DateTimeKind.Utc), Now, utc));
    }

    [Fact]
    public void ACustomRangeIsWholeDaysBothEndsIncludedAndMayBeBackwards()
    {
        var utc = TimeZoneInfo.Utc;
        var range = SearchDateRange.Custom(new DateTime(2026, 3, 10), new DateTime(2026, 3, 12));
        Assert.True(range.Contains(new DateTime(2026, 3, 10, 0, 0, 0, DateTimeKind.Utc), Now, utc));
        Assert.True(range.Contains(new DateTime(2026, 3, 12, 23, 59, 59, DateTimeKind.Utc), Now, utc));
        Assert.False(range.Contains(new DateTime(2026, 3, 13, 0, 0, 0, DateTimeKind.Utc), Now, utc));
        Assert.False(range.Contains(new DateTime(2026, 3, 9, 23, 59, 59, DateTimeKind.Utc), Now, utc));
        var backwards = SearchDateRange.Custom(new DateTime(2026, 3, 12), new DateTime(2026, 3, 10));
        Assert.True(backwards.Contains(new DateTime(2026, 3, 11, 0, 0, 0, DateTimeKind.Utc), Now, utc));
    }

    [Fact]
    public void ASizeFilterComparesInBinaryUnitsAndExcludesFolders()
    {
        var larger = new SearchFilterSet([new SearchFilter.OfSize(SizeComparison.LargerThan, 1, SizeUnit.Kilobytes)]);
        Assert.True(larger.Accepts(File("a", 1025)));
        Assert.False(larger.Accepts(File("a", 1024)));
        Assert.False(larger.Accepts(Folder("d")));
        var smaller = new SearchFilterSet([new SearchFilter.OfSize(SizeComparison.SmallerThan, 2.5, SizeUnit.Megabytes)]);
        Assert.True(smaller.Accepts(File("a", 2_000_000)));
        Assert.False(smaller.Accepts(File("a", 3_000_000)));
    }

    [Fact]
    public void FiltersAreAnd()
    {
        var set = new SearchFilterSet(
            [new SearchFilter.OfKind(SearchKind.Image), new SearchFilter.Modified(SearchDateRange.Last7Days), new SearchFilter.OfSize(SizeComparison.LargerThan, 5, SizeUnit.Kilobytes)], Now);
        Assert.True(set.Accepts(File("a.png", 10_000, Now.AddDays(-1))));
        Assert.False(set.Accepts(File("a.txt", 10_000, Now.AddDays(-1))));
        Assert.False(set.Accepts(File("a.png", 10_000, Now.AddDays(-9))));
        Assert.False(set.Accepts(File("a.png", 100, Now.AddDays(-1))));
        Assert.True(SearchFilterSet.None.Accepts(File("whatever")));
    }

    [Fact]
    public void AnEarlyNoComesFromTheExtensionAlone()
    {
        var images = new SearchFilterSet([new SearchFilter.OfKind(SearchKind.Image)]);
        Assert.True(images.RejectsExtension("txt"));
        Assert.False(images.RejectsExtension("png"));
        Assert.False(images.RejectsExtension("weird")); // an extension the table does not know is never rejected early
        Assert.True(new SearchFilterSet([new SearchFilter.OfKind(SearchKind.Folder)]).RejectsExtension("png"));
        Assert.False(SearchFilterSet.None.RejectsExtension("png"));
    }

    [Fact]
    public void AnEarlyNoFromSizeAndDate()
    {
        var set = new SearchFilterSet([new SearchFilter.OfSize(SizeComparison.LargerThan, 1, SizeUnit.Megabytes), new SearchFilter.Modified(SearchDateRange.Last7Days)], Now);
        Assert.True(set.Rejects(100, Now));
        Assert.True(set.Rejects(5_000_000, Now.AddDays(-30)));
        Assert.False(set.Rejects(5_000_000, Now.AddDays(-1)));
    }

    [Theory]
    [InlineData("2.5", 2.5)]
    [InlineData("2,5", 2.5)]
    [InlineData("1,000,000", 1_000_000)]
    [InlineData("1.000,5", 1000.5)]
    [InlineData("1,000.5", 1000.5)]
    [InlineData(" 10 ", 10)]
    [InlineData("0", 0)]
    public void AnAmountReadsEitherSeparator(string text, double expected) => Assert.Equal(expected, SearchFilters.ParseAmount(text));

    [Theory]
    [InlineData("")]
    [InlineData("abc")]
    [InlineData("-1")]
    [InlineData("1.2.3,4,5.6")]
    [InlineData("2000000")]
    [InlineData("1e5")]
    public void ANonNumberIsNull(string text) => Assert.Null(SearchFilters.ParseAmount(text));

    [Fact]
    public void OneFilterPerAttributeTheFirstWins()
    {
        var kept = SearchFilters.Normalized([new SearchFilter.OfKind(SearchKind.Image), new SearchFilter.OfKind(SearchKind.Pdf), new SearchFilter.Modified(SearchDateRange.Today)]);
        Assert.Equal([new SearchFilter.OfKind(SearchKind.Image), new SearchFilter.Modified(SearchDateRange.Today)], kept);
    }

    [Fact]
    public void AddFilterTakesTheNextUnusedAttribute()
    {
        Assert.Equal(SearchFilterAttribute.Kind, SearchFilters.NextAttribute([]));
        Assert.Equal(SearchFilterAttribute.Modified, SearchFilters.NextAttribute([new SearchFilter.OfKind(SearchKind.Image)]));
        Assert.Null(SearchFilters.NextAttribute(Enum.GetValues<SearchFilterAttribute>().Select(SearchFilter.Starter)));
        Assert.Equal(new SearchFilter.OfSize(SizeComparison.LargerThan, 1, SizeUnit.Megabytes), SearchFilter.Starter(SearchFilterAttribute.Size));
    }

    [Fact]
    public void ChangingARowsAttributeGivesAStarterUnlessTheOtherRowHasIt()
    {
        var rows = new SearchFilter[] { new SearchFilter.OfKind(SearchKind.Pdf), new SearchFilter.Modified(SearchDateRange.Today) };
        var changed = SearchFilters.Changing(rows, 0, SearchFilterAttribute.Size);
        Assert.Equal(SearchFilterAttribute.Size, changed[0].Attribute);
        Assert.Equal(rows[1], changed[1]);
        Assert.Same(rows, SearchFilters.Changing(rows, 0, SearchFilterAttribute.Modified)); // the other row has it
        Assert.Same(rows, SearchFilters.Changing(rows, 0, SearchFilterAttribute.Kind));
        Assert.Same(rows, SearchFilters.Changing(rows, 5, SearchFilterAttribute.Size));
    }

    [Fact]
    public void FiltersRoundTripThroughTheirTextForm()
    {
        foreach (var filter in new SearchFilter[]
        {
            new SearchFilter.OfKind(SearchKind.Pdf), new SearchFilter.Modified(SearchDateRange.Last30Days),
            new SearchFilter.Modified(SearchDateRange.Custom(new DateTime(2026, 1, 2), new DateTime(2026, 3, 4))),
            new SearchFilter.OfSize(SizeComparison.SmallerThan, 2.5, SizeUnit.Gigabytes),
        })
            Assert.Equal(filter, SearchFilters.Parse(SearchFilters.Describe(filter)));
        Assert.Equal("size:largerThan:1:megabytes", SearchFilters.Describe(SearchFilter.Starter(SearchFilterAttribute.Size)));
        Assert.Equal("modified:last7Days", SearchFilters.Describe(SearchFilter.Starter(SearchFilterAttribute.Modified)));
        Assert.Null(SearchFilters.Parse("nonsense"));
    }

    [Fact]
    public void ASpecIsTheSameSearchWhenItsFiltersAre()
    {
        var a = new SearchSpec("x") { Filters = [new SearchFilter.OfKind(SearchKind.Image)], Match = SearchMatch.NameAndContents };
        var b = new SearchSpec("x") { Filters = [new SearchFilter.OfKind(SearchKind.Image)], Match = SearchMatch.NameAndContents };
        Assert.Equal(a, b);
        Assert.NotEqual(a, b with { Filters = [] });
        Assert.NotEqual(a, b with { Match = SearchMatch.Name });
        Assert.Equal(a.GetHashCode(), b.GetHashCode());
    }
}

public class SearchFilterLabelTests
{
    [Fact]
    public void TheWordsOfTheRows()
    {
        Assert.Equal("Name and contents", SearchFilterLabels.MatchTitle(SearchMatch.NameAndContents));
        Assert.Equal("Date modified", SearchFilterLabels.AttributeTitle(SearchFilterAttribute.Modified));
        Assert.Equal("PDF", SearchFilterLabels.KindTitle(SearchKind.Pdf));
        Assert.Equal("Last 7 days", SearchFilterLabels.DateTitle(DateRangeKind.Last7Days));
        Assert.Equal("is larger than", SearchFilterLabels.ComparisonTitle(SizeComparison.LargerThan));
    }

    [Fact]
    public void TheStatusLineNamesTheFilters()
    {
        var culture = System.Globalization.CultureInfo.InvariantCulture;
        Assert.Equal("Images", SearchFilterLabels.FilterPhrase(new SearchFilter.OfKind(SearchKind.Image), culture));
        Assert.Equal("last 7 days", SearchFilterLabels.FilterPhrase(new SearchFilter.Modified(SearchDateRange.Last7Days), culture));
        Assert.Equal("larger than 2.5 KB", SearchFilterLabels.FilterPhrase(new SearchFilter.OfSize(SizeComparison.LargerThan, 2.5, SizeUnit.Kilobytes), culture));
        Assert.Equal("smaller than 10 MB", SearchFilterLabels.FilterPhrase(new SearchFilter.OfSize(SizeComparison.SmallerThan, 10, SizeUnit.Megabytes), culture));
        var one = SearchFilterLabels.FilterPhrase(new SearchFilter.Modified(SearchDateRange.Custom(new DateTime(2026, 1, 2), new DateTime(2026, 1, 2))), culture);
        var range = SearchFilterLabels.FilterPhrase(new SearchFilter.Modified(SearchDateRange.Custom(new DateTime(2026, 1, 2), new DateTime(2026, 3, 4))), culture);
        Assert.DoesNotContain("–", one);
        Assert.Contains("–", range);
        Assert.Equal("12 results in Downloads and below · Images · last 7 days", SearchFilterLabels.Status(12, false, false, SearchScope.Subfolders, "Downloads",
            [new SearchFilter.OfKind(SearchKind.Image), new SearchFilter.Modified(SearchDateRange.Last7Days)]));
        Assert.Equal("12 results in Downloads and below", SearchFilterLabels.Status(12, false, false, SearchScope.Subfolders, "Downloads", []));
        Assert.Equal("Searching… 3 found", SearchFilterLabels.Status(3, true, false, SearchScope.Subfolders, "x", [new SearchFilter.OfKind(SearchKind.Pdf)]));
    }

    [Fact]
    public void NothingFoundSaysWhatWasSearchedAndSuggestsRemovingAFilter()
    {
        Assert.Equal("Nothing in Downloads or its subfolders has “auth” in its name or contents.",
            SearchFilterLabels.NothingFound("auth", "Downloads", SearchScope.Subfolders, SearchMatch.NameAndContents, []));
        Assert.Equal("Nothing in Downloads has “auth” in its name. Try removing a filter.",
            SearchFilterLabels.NothingFound("auth", "Downloads", SearchScope.Folder, SearchMatch.Name, [new SearchFilter.OfKind(SearchKind.Pdf)]));
    }

    [Fact]
    public void TheNoteSaysWhatWasNotRead()
    {
        var culture = System.Globalization.CultureInfo.InvariantCulture;
        Assert.Null(SearchFilterLabels.ContentsNote(0, false, culture: culture));
        Assert.Equal("1 file over 8 MB was not searched inside.", SearchFilterLabels.ContentsNote(1, false, culture: culture));
        Assert.Equal("3 files over 8 MB were not searched inside.", SearchFilterLabels.ContentsNote(3, false, culture: culture));
        Assert.Equal("Searching inside files stopped after 500 MB; the rest were matched by name only.", SearchFilterLabels.ContentsNote(0, true, culture: culture));
        Assert.Equal("1 file over 8 MB was not searched inside. Searching inside files stopped after 500 MB; the rest were matched by name only.",
            SearchFilterLabels.ContentsNote(1, true, culture: culture));
    }

    [Fact]
    public void AMatchTooltipCountsAndNamesTheLine()
    {
        var culture = System.Globalization.CultureInfo.InvariantCulture;
        Assert.Equal("1 match, on line 7", SearchFilterLabels.MatchSummary(1, 7, culture));
        Assert.Equal("3 matches, the first on line 12", SearchFilterLabels.MatchSummary(3, 12, culture));
    }
}

public class ContentSearchWalkTests : IDisposable
{
    private readonly string root = Directory.CreateTempSubdirectory("se-walk-").FullName;

    public void Dispose() => Directory.Delete(root, true);

    private void Make(string relative, string text)
    {
        var path = Path.Combine(root, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
    }

    private static async Task<(List<string> Hits, Dictionary<string, ContentMatch> Notes, SearchSummary Summary)> RunAsync(SearchRequest request)
    {
        var hits = new List<string>();
        var notes = new Dictionary<string, ContentMatch>();
        SearchSummary? summary = null;
        await foreach (var e in SearchEngine.Run(request))
        {
            hits.AddRange(e.Hits.Select(h => h.Name));
            foreach (var (path, note) in e.Notes ?? new Dictionary<string, ContentMatch>()) notes[Path.GetFileName(path)] = note;
            summary = e.Summary ?? summary;
        }
        return (hits.Order(StringComparer.Ordinal).ToList(), notes, summary!);
    }

    [Fact]
    public async Task FindsTextInsideFilesWithASnippetAndSkipsTheRest()
    {
        Make("a.txt", "nothing\nthe needle is here");
        Make("sub/b.md", "needle needle");
        Make("sub/c.txt", "haystack");
        File.WriteAllBytes(Path.Combine(root, "d.png"), [0, 1, .. "needle"u8.ToArray()]);
        Make("needle-name.txt", "no text hit");
        var request = new SearchRequest(root, "needle", SearchScope.Subfolders, true, false) { Contents = ContentReader.Create("needle") };
        var (hits, notes, summary) = await RunAsync(request);
        Assert.Equal(["a.txt", "b.md", "needle-name.txt"], hits);
        Assert.Equal(2, notes["a.txt"].Line);
        Assert.Equal("the needle is here", notes["a.txt"].Snippet);
        Assert.Equal(2, notes["b.md"].Count);
        Assert.False(notes.ContainsKey("needle-name.txt")); // found by name only
        Assert.Equal(0, summary.ContentTooLarge);
    }

    [Fact]
    public async Task ANameSearchOpensNoFile()
    {
        Make("a.txt", "needle");
        var (hits, notes, _) = await RunAsync(new SearchRequest(root, "needle", SearchScope.Subfolders, true, false));
        Assert.Empty(hits);
        Assert.Empty(notes);
    }

    [Fact]
    public async Task ABigFileIsCountedInTheSummary()
    {
        Make("big.txt", new string('a', 3000) + "needle");
        Make("ok.txt", "needle");
        var reader = ContentReader.Create("needle", new ContentSearchOptions(MaxFileBytes: 1000));
        var (hits, _, summary) = await RunAsync(new SearchRequest(root, "needle", SearchScope.Subfolders, true, false) { Contents = reader });
        Assert.Equal(["ok.txt"], hits);
        Assert.Equal(1, summary.ContentTooLarge);
        Assert.Equal("1 file over 1 MB was not searched inside.", SearchFilterLabels.ContentsNote(summary.ContentTooLarge, false, new ContentSearchOptions(MaxFileBytes: 1_000_000)));
    }

    [Fact]
    public async Task FiltersNarrowNameHitsToo()
    {
        Make("report.txt", "x");
        Make("report.png", "x");
        Make("report-big.txt", new string('x', 5000));
        var filters = new SearchFilterSet([new SearchFilter.OfKind(SearchKind.Document), new SearchFilter.OfSize(SizeComparison.LargerThan, 1, SizeUnit.Kilobytes)]);
        var (hits, _, _) = await RunAsync(new SearchRequest(root, "report", SearchScope.Subfolders, true, false) { Filters = filters });
        Assert.Equal(["report-big.txt"], hits);
    }

    [Fact]
    public async Task FiltersAreAppliedBeforeAFileIsReadAndContentHitsObeyThem()
    {
        Make("a.txt", "needle");
        Make("b.md", "needle");
        var filters = new SearchFilterSet([new SearchFilter.OfKind(SearchKind.Code)]);
        var reader = ContentReader.Create("needle");
        var (hits, _, _) = await RunAsync(new SearchRequest(root, "needle", SearchScope.Subfolders, true, false) { Contents = reader, Filters = filters });
        Assert.Empty(hits);
        Assert.Equal(0, reader!.BytesRead);
    }

    [Fact]
    public async Task ALinkedFileIsNotFollowed()
    {
        Make("real/a.txt", "needle");
        var target = Path.Combine(root, "real", "a.txt");
        var link = Path.Combine(root, "link.txt");
        try { File.CreateSymbolicLink(link, target); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { return; } // no privilege to make one here
        var (hits, _, _) = await RunAsync(new SearchRequest(root, "needle", SearchScope.Subfolders, true, false) { Contents = ContentReader.Create("needle") });
        Assert.Equal(["a.txt"], hits);
    }
}
