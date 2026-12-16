using System.Diagnostics;

namespace SuperExplorer.Core.Tests;

public class NameFoldingTests
{
    [Theory]
    [InlineData("Résumé", "resume")]
    [InlineData("Re\u0301sume\u0301", "resume")]   // decomposed
    [InlineData("Straße", "strasse")]
    [InlineData("Ærø", "aero")]
    [InlineData("Łódź", "lodz")]
    [InlineData("REPORT.PDF", "report.pdf")]
    public void FoldsCaseAndAccents(string name, string key) => Assert.Equal(key, NameFolding.Fold(name));

    [Fact]
    public void ComposedAndDecomposedMatchEachOther()
    {
        Assert.True(NameFolding.Contains("Résumé.docx", "resume"));
        Assert.True(NameFolding.Contains("Re\u0301sume\u0301.docx", "RÉSUMÉ"));
        Assert.True(NameFolding.Contains("resume.docx", "résumé"));
        Assert.False(NameFolding.Contains("cv.docx", "resume"));
    }

    [Fact]
    public void AnEmptyNeedleMatchesNothing()
    {
        Assert.False(NameFolding.Contains("a.txt", ""));
        Assert.True(new NameMatcher("  ").IsEmpty == false); // blanks are text; the caller trims
        Assert.Empty(NameFolding.MatchRanges("", "a.txt"));
    }

    [Fact]
    public void RangesAreInTheOriginalText()
    {
        var found = NameFolding.MatchRanges("res", "Résumé-resume.txt");
        Assert.Equal([new TextRange(0, 3), new TextRange(7, 3)], found);
    }

    [Fact]
    public void ARangeKeepsTheMarksOfADecomposedLetter()
    {
        // "e" + combining acute, then "s": matching "es" covers all three units
        var found = NameFolding.MatchRanges("es", "xe\u0301sy");
        Assert.Equal([new TextRange(1, 3)], found);
    }

    [Fact]
    public void SharpSMatchesDoubleS()
    {
        var found = NameFolding.MatchRanges("ss", "Straße");
        Assert.Equal([new TextRange(4, 1)], found);
        Assert.Single(NameFolding.MatchRanges("strasse", "Straße"));
    }

    [Fact]
    public void RangesDoNotOverlapAndSurrogatesStayWhole()
    {
        Assert.Equal([new TextRange(0, 2), new TextRange(2, 2)], NameFolding.MatchRanges("aa", "aaaa"));
        var found = NameFolding.MatchRanges("x", "😀x😀");
        Assert.Equal([new TextRange(2, 1)], found);
    }
}

public sealed class SearchEngineTests : IDisposable
{
    private readonly string root = Path.Combine(Path.GetTempPath(), "se-search-" + Guid.NewGuid().ToString("N")[..8]);

    public SearchEngineTests() => Directory.CreateDirectory(root);
    public void Dispose()
    {
        try { Directory.Delete(root, true); } catch (IOException) { }
    }

    private void File(string relative, string text = "x")
    {
        var path = Path.Combine(root, relative);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        System.IO.File.WriteAllText(path, text);
    }

    private static async Task<(List<FileEntry> Hits, SearchSummary Summary)> RunAsync(SearchRequest request, CancellationToken cancel = default)
    {
        var hits = new List<FileEntry>();
        SearchSummary? summary = null;
        await foreach (var e in SearchEngine.Run(request, cancel))
        {
            hits.AddRange(e.Hits);
            summary = e.Summary ?? summary;
        }
        return (hits, summary!);
    }

    private SearchRequest Request(string text, SearchScope scope = SearchScope.Subfolders, bool skip = true, bool hidden = false) =>
        new(PathUtil.Normalize(root), text, scope, skip, hidden);

    [Fact]
    public async Task FindsNamesBelowTheFolderIgnoringCaseAndAccents()
    {
        File("Résumé.docx"); File("sub/deeper/RESUME-old.txt"); File("sub/other.txt"); File("Notes/résumé draft.md");
        var (hits, summary) = await RunAsync(Request("resume"));
        Assert.Equal(["RESUME-old.txt", "Résumé.docx", "résumé draft.md"], hits.Select(h => h.Name).Order(StringComparer.Ordinal).ToList());
        Assert.False(summary.Truncated);
        Assert.Equal(3, summary.Hits);
        Assert.Equal(4, summary.FoldersScanned); // root, sub, deeper, Notes
    }

    [Fact]
    public async Task FoldersAreHitsToo()
    {
        File("alpha/inner.txt"); File("beta.txt");
        var (hits, _) = await RunAsync(Request("alp"));
        var hit = Assert.Single(hits);
        Assert.True(hit.IsDirectory);
        Assert.Equal(PathUtil.Combine(PathUtil.Normalize(root), "alpha"), hit.Path);
    }

    [Fact]
    public async Task ThisFolderOnlyDoesNotGoDown()
    {
        File("a1.txt"); File("sub/a2.txt");
        var (hits, summary) = await RunAsync(Request("a", SearchScope.Folder));
        Assert.Equal(["a1.txt"], hits.Select(h => h.Name));
        Assert.Equal(1, summary.FoldersScanned);
    }

    [Fact]
    public async Task HeavyFoldersAreNotEnteredWhileTheSwitchIsOn()
    {
        File("node_modules/pkg/needle.js"); File(".git/needle.cfg"); File("bin/needle.dll"); File("src/needle.cs");
        var (on, _) = await RunAsync(Request("needle"));
        Assert.Equal(["needle.cs"], on.Select(h => h.Name));
        var (off, _) = await RunAsync(Request("needle", skip: false));
        Assert.Equal(4, off.Count);
    }

    [Fact]
    public async Task AHeavyFolderCanItselfBeAHit()
    {
        File("node_modules/pkg/x.js");
        var (hits, _) = await RunAsync(Request("node_mod"));
        Assert.Equal(["node_modules"], hits.Select(h => h.Name));
    }

    [Fact]
    public async Task HiddenItemsOnlyWhenAsked()
    {
        File("shown/thing.txt"); File("hid/thing2.txt"); File("hidden-thing.txt");
        System.IO.File.SetAttributes(Path.Combine(root, "hid"), FileAttributes.Directory | FileAttributes.Hidden);
        System.IO.File.SetAttributes(Path.Combine(root, "hidden-thing.txt"), FileAttributes.Hidden);
        var (without, _) = await RunAsync(Request("thing"));
        Assert.Equal(["thing.txt"], without.Select(h => h.Name));
        var (with, _) = await RunAsync(Request("thing", hidden: true));
        Assert.Equal(3, with.Count);
    }

    [Fact]
    public async Task JunctionsAreNeverFollowed()
    {
        File("real/target-file.txt");
        var link = Path.Combine(root, "link");
        var run = Process.Start(new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{link}\" \"{Path.Combine(root, "real")}\"")
            { CreateNoWindow = true, UseShellExecute = false, RedirectStandardOutput = true });
        run!.WaitForExit();
        Assert.True(Directory.Exists(link), "the junction was not made");
        var (hits, _) = await RunAsync(Request("target-file"));
        var hit = Assert.Single(hits); // once, through the real folder; never again through the link
        Assert.Contains(@"\real\", hit.Path);
        // the link itself is a place a name can match, and is marked as one
        var (links, _) = await RunAsync(Request("link"));
        Assert.Equal(LinkKind.Junction, Assert.Single(links).Link);
        Directory.Delete(link); // removes the junction, not its target
    }

    [Fact]
    public async Task TheCapStopsTheWalkAndSaysSo()
    {
        for (var i = 0; i < 300; i++) File($"d{i % 10}/match-{i}.txt");
        var (hits, summary) = await RunAsync(Request("match") with { MaxResults = 100 });
        Assert.Equal(100, hits.Count);
        Assert.True(summary.Truncated);
        Assert.False(summary.Cancelled);
        Assert.Equal(hits.Count, hits.Select(h => h.Path).Distinct().Count());
    }

    [Fact]
    public async Task CancellingStopsTheWalkAtOnce()
    {
        for (var i = 0; i < 400; i++) File($"d{i % 20}/e{i % 7}/file-{i}.txt");
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();
        var (hits, summary) = await RunAsync(Request("file"), cancel.Token);
        Assert.True(summary.Cancelled);
        Assert.True(hits.Count < 400);
    }

    [Fact]
    public async Task CancellingInTheMiddleEndsWithADoneEvent()
    {
        for (var i = 0; i < 2000; i++) File($"d{i % 40}/file-{i}.txt");
        using var cancel = new CancellationTokenSource();
        var seen = 0;
        var asked = 0;
        SearchSummary? summary = null;
        // the walk must not be over before the cancel comes: after the first batch it waits for it
        var request = Request("file") with
        {
            Accepts = _ =>
            {
                if (Interlocked.Increment(ref asked) > 100) SpinWait.SpinUntil(() => cancel.IsCancellationRequested, 10_000);
                return true;
            },
        };
        await foreach (var e in SearchEngine.Run(request, cancel.Token))
        {
            seen += e.Hits.Count;
            if (seen > 0) cancel.Cancel();
            summary = e.Summary ?? summary;
        }
        // a walk that finished before the cancel was seen is simply done: either way the stream ends with a summary
        Assert.NotNull(summary);
        Assert.True(summary!.Cancelled || seen == 2000);
    }

    [Fact]
    public async Task AFilterCanRefuseAHit()
    {
        File("a.txt"); File("a.md");
        var (hits, _) = await RunAsync(Request("a.") with { Accepts = e => e.Extension == "md" });
        Assert.Equal(["a.md"], hits.Select(h => h.Name));
    }

    [Fact]
    public async Task AnUnreadableFolderIsSkippedNotFatal()
    {
        File("ok/needle.txt");
        var (hits, summary) = await RunAsync(Request("needle") with { Root = Path.Combine(root, "missing") });
        Assert.Empty(hits);
        Assert.Equal(1, summary.Unreadable);
    }

    [Fact]
    public async Task BlankTextFindsNothing()
    {
        File("a.txt");
        var (hits, summary) = await RunAsync(Request(""));
        Assert.Empty(hits);
        Assert.Equal(0, summary.FoldersScanned);
    }
}

public class SearchTextTests
{
    [Fact]
    public void TheFolderColumnIsTheTrailBelowTheSearchedFolder()
    {
        Assert.Equal("Projects", SearchText.FolderOf(@"C:\Work\Projects", @"C:\Work\Projects\a.txt", SearchScope.Subfolders));
        Assert.Equal(@"Projects\api\v2", SearchText.FolderOf(@"C:\Work\Projects", @"C:\Work\Projects\api\v2\a.txt", SearchScope.Subfolders));
        Assert.Equal(@"C:\Work\Projects\api", SearchText.FolderOf(@"C:\Work\Projects", @"C:\Work\Projects\api\a.txt", SearchScope.ThisPc));
        Assert.Equal(@"C:", SearchText.FolderOf(@"C:\", @"C:\a.txt", SearchScope.Subfolders));
        Assert.Equal(@"C:\other", SearchText.FolderOf(@"C:\Work", @"C:\other\a.txt", SearchScope.Subfolders));
    }

    [Fact]
    public void StatusLines()
    {
        Assert.Equal("Searching…", SearchText.Status(0, true, false, SearchScope.Subfolders, "Work"));
        Assert.Equal("1 result in Work and below", SearchText.Status(1, false, false, SearchScope.Subfolders, "Work"));
        Assert.Equal("12 results in Work", SearchText.Status(12, false, false, SearchScope.Folder, "Work"));
        Assert.StartsWith("Showing the first 5,000 results", SearchText.Status(5000, false, true, SearchScope.Subfolders, "Work"));
    }
}

public class PaneSearchTests
{
    private static PaneState Pane() => new(@"C:\Work");

    [Fact]
    public void BlankTextIsNoSearch()
    {
        var pane = Pane();
        Assert.False(pane.SetSearch(new SearchSpec("  ")));
        Assert.Null(pane.Search);
        Assert.True(pane.SetSearch(new SearchSpec("a")));
        Assert.True(pane.IsSearching);
        Assert.False(pane.SetSearch(new SearchSpec("a")));
        Assert.True(pane.SetSearch(new SearchSpec("")));
        Assert.Null(pane.Search);
    }

    [Fact]
    public void BackClosesTheSearchBeforeItTouchesTheHistory()
    {
        var pane = Pane();
        pane.Navigate(@"C:\Work\Sub");
        pane.SetSearch(new SearchSpec("a"));
        Assert.True(pane.CanGoBack);
        Assert.True(pane.GoBack());
        Assert.Null(pane.Search);
        Assert.Equal(@"C:\Work\Sub", pane.Path);
        Assert.Equal(1, pane.HistoryIndex);
        Assert.True(pane.GoBack());
        Assert.Equal(@"C:\Work", pane.Path);
    }

    [Fact]
    public void ABackWithNoHistoryStillClosesTheSearch()
    {
        var pane = Pane();
        pane.SetSearch(new SearchSpec("a"));
        Assert.True(pane.CanGoBack);
        Assert.True(pane.GoBack());
        Assert.False(pane.CanGoBack);
    }

    [Fact]
    public void ClosingKeepsTheFolderHitsSelectedElseBringsBackTheOldSelection()
    {
        var pane = Pane();
        pane.SetSelection([@"C:\Work\keep.txt"]);
        pane.SetSearch(new SearchSpec("a"));
        pane.SetSelection([@"C:\Work\sub\deep.txt"]);
        pane.CloseSearch();
        Assert.Equal([@"C:\Work\keep.txt"], pane.Selection);

        pane.SetSearch(new SearchSpec("a"));
        pane.SetSelection([@"C:\Work\sub\deep.txt", @"C:\Work\here.txt"]);
        pane.CloseSearch();
        Assert.Equal([@"C:\Work\here.txt"], pane.Selection);
    }

    [Fact]
    public void NavigatingAwayEndsTheSearch()
    {
        var pane = Pane();
        pane.SetSearch(new SearchSpec("a"));
        pane.Navigate(@"C:\Work\Sub", [@"C:\Work\Sub\x"]);
        Assert.Null(pane.Search);
        Assert.Equal([@"C:\Work\Sub\x"], pane.Selection);
    }

    [Fact]
    public void TheSessionNeverSavesAHitFromBelow()
    {
        var pane = Pane();
        pane.SetSearch(new SearchSpec("a"));
        pane.SetSelection([@"C:\Work\sub\deep.txt", @"C:\Work\here.txt"]);
        Assert.Equal([@"C:\Work\here.txt"], pane.SessionSnapshot().Selection);
    }
}
