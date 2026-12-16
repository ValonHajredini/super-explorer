using System.Globalization;
using System.Diagnostics;
using System.Text;
using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_18 · Search inside files and filter the results. Fixtures only; "This PC" searches a fixture folder (SE_SEARCH_ROOT), never the
/// real index. The text goes into the box and the amount boxes through UI Automation; choices from lists are made by the commands
/// (a pop-up's items cannot be reached the same way), and the strip's own controls are driven where UI Automation can.
/// </summary>
public class W18_SearchContentsTests(ITestOutputHelper output)
{
    private static JsonElement Feature(AppState state) => state.Feature("search");
    private static JsonElement Pane(AppState state) => Feature(state).GetProperty("pane");
    private static JsonElement List(AppState state) => Feature(state).GetProperty("list");
    private static int Count(AppState state) => Pane(state).GetProperty("count").GetInt32();
    private static bool Searching(AppState state) => Pane(state).GetProperty("active").GetBoolean();

    private static bool Found(AppState state, int count) =>
        Searching(state) && !Pane(state).GetProperty("running").GetBoolean() && Count(state) == count && state.Pane.LoadState == "loaded";

    private static List<string> Names(IReadOnlyList<UIElement> elements) => elements.EntryNames().Order(StringComparer.Ordinal).ToList();

    private static async Task Type(SuperExplorerApp app, string text)
    {
        // no WaitForElement here: it walks the whole tree on the app's UI thread (over a second with the shell's present size) and
        // would count as a stall of its own; the box is there from launch and SetText finds it by a cheap first-match search
        app.SetText("search.field", text);
        await Task.CompletedTask;
    }

    private static Dictionary<string, (string Found, List<string> Bold, string Tip)> Snippets(AppState state) =>
        List(state).GetProperty("rows").EnumerateArray().ToDictionary(
            r => r.GetProperty("name").GetString()!,
            r => (r.GetProperty("found").GetString()!, r.GetProperty("foundBold").EnumerateArray().Select(b => b.GetString()!).ToList(),
                r.GetProperty("foundTip").GetString()!));

    private static async Task Filters(SuperExplorerApp app, params string[] filters)
    {
        var answer = await app.SendAsync("search.test.filters", new Dictionary<string, object?> { ["filters"] = filters });
        Assert.Equal(filters.Length, answer.GetProperty("filters").GetArrayLength());
    }

    private static Fixture Tree()
    {
        var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["notes.txt"] = "first line\nthe quarterly NEEDLE is here\nand a needle again",
            ["sub/plan.md"] = "# Plan\nnothing\nneedle",
            ["sub/deeper/code.cs"] = "// no match here\nvar x = 1;",
            ["sub/deeper/needle-in-name.txt"] = "plain words",
            ["other.txt"] = "haystack",
            ["image.png"] = "needle but binary by its name",
        });
        File.WriteAllBytes(fixture.At("blob.dat"), [0, 1, 2, .. "needle"u8.ToArray()]);
        File.WriteAllBytes(fixture.At("fake.txt"), [0, 0, 0, .. "needle"u8.ToArray()]); // looks text by name, binary by bytes
        return fixture;
    }

    [Fact]
    public async Task ContentsSearchFindsTextShowsASnippetAndNeverOpensBinaries()
    {
        using var fixture = Tree();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Type(app, "needle");
            // names only: just the one file named for it
            await app.WaitUntilStateAsync("one name hit", s => Found(s, 1));
            Assert.Equal("name", Pane(await app.StateAsync()).GetProperty("match").GetString());

            // the switch, through its radio button
            await app.SelectAsync("search.match.contents");
            var state = await app.WaitUntilStateAsync("the contents hits", s => Found(s, 3));
            Assert.Equal(["needle-in-name.txt", "notes.txt", "plan.md"], Names(await app.WaitUntilAsync("rows", e => e.EntryNames().Count == 3)));
            Assert.NotNull((await app.WaitUntilAsync("the Found text column", e => e.WithId("column:match") != null)).WithId("column:match"));

            state = await app.WaitUntilStateAsync("snippets with the match in bold", s =>
                Snippets(s) is var m && m.Count == 3 && m["notes.txt"].Bold.Count > 0 && m["plan.md"].Bold.Count > 0);
            var snippets = Snippets(state);
            Assert.Equal("the quarterly NEEDLE is here", snippets["notes.txt"].Found);
            Assert.Equal(["NEEDLE"], snippets["notes.txt"].Bold);
            Assert.Equal("needle", snippets["plan.md"].Found);
            Assert.Equal("2 matches, the first on line 2", snippets["notes.txt"].Tip);
            Assert.Equal("", snippets["needle-in-name.txt"].Found); // found by its name only
            Assert.Equal(2, Pane(state).GetProperty("withText").GetInt32());
            Assert.Equal(0, Pane(state).GetProperty("tooLarge").GetInt32()); // nothing was too large
            Assert.Null(Pane(state).GetProperty("note").GetString());
            app.Screenshot("w_18-search-contents");

            // and back
            Assert.True(await app.CommandAsync("search.match.name"));
            await app.WaitUntilStateAsync("names only again", s => Found(s, 1));
            await app.WaitUntilAsync("no snippet column", e => e.WithId("column:match") == null);
            Assert.True(await app.CommandAsync("search.match.contents"));
            await app.WaitUntilStateAsync("contents again", s => Found(s, 3));
        });
    }

    [Fact]
    public async Task UtfEightUtfSixteenAndLegacyCodePagesAreRead()
    {
        using var fixture = Fixture.Make();
        File.WriteAllText(fixture.At("utf8.txt"), "un café noir", new UTF8Encoding(false));
        File.WriteAllText(fixture.At("utf8bom.txt"), "un café noir", new UTF8Encoding(true));
        File.WriteAllText(fixture.At("utf16.txt"), "un café noir", Encoding.Unicode);
        File.WriteAllText(fixture.At("utf16be.txt"), "un café noir", Encoding.BigEndianUnicode);
        File.WriteAllBytes(fixture.At("legacy.txt"), [.. "un caf"u8.ToArray(), 0xE9, .. " noir"u8.ToArray()]);
        File.WriteAllText(fixture.At("without.txt"), "un cafe noir"); // accents are folded
        File.WriteAllText(fixture.At("elsewhere.txt"), "tea");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("search.match.contents"));
            await Type(app, "café");
            var state = await app.WaitUntilStateAsync("every encoding", s => Found(s, 6));
            Assert.Equal(["legacy.txt", "utf16.txt", "utf16be.txt", "utf8.txt", "utf8bom.txt", "without.txt"],
                Names(await app.WaitUntilAsync("rows", e => e.EntryNames().Count == 6)));
            state = await app.WaitUntilStateAsync("snippets", s => Snippets(s).Values.All(v => v.Found.Length > 0));
            Assert.All(Snippets(state).Values.Where(v => v.Found.Contains('é')), v => Assert.Equal("un café noir", v.Found));
        });
    }

    [Fact]
    public async Task AFileOverEightMegabytesIsSkippedAndCountedInANote()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["small.txt"] = "needle" });
        await using (var big = File.Create(fixture.At("big.log")))
        {
            var line = "padding padding padding\n"u8.ToArray();
            for (var written = 0; written < 8_500_000; written += line.Length) big.Write(line);
            big.Write("needle\n"u8);
        }
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("search.match.contents"));
            await Type(app, "needle");
            var state = await app.WaitUntilStateAsync("the small one", s => Found(s, 1));
            Assert.Equal(["small.txt"], Names(await app.WaitUntilAsync("row", e => e.EntryNames().Count == 1)));
            Assert.Equal(1, Pane(state).GetProperty("tooLarge").GetInt32());
            Assert.Equal("1 file over 8 MB was not searched inside.", Pane(state).GetProperty("note").GetString());
            var elements = await app.WaitUntilAsync("the note on screen", e => e.Text("search.note") == "1 file over 8 MB was not searched inside.");
            Assert.NotNull(elements.WithId("search.note"));
        });
    }

    [Fact]
    public async Task FiltersNarrowByKindDateAndSizeAndSurviveEndingTheSearch()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["report-old.pdf"] = Fixture.Bytes(2000), ["report-new.pdf"] = Fixture.Bytes(2000), ["report-pic.png"] = Fixture.Bytes(2000),
            ["report-big.txt"] = Fixture.Bytes(3_000_000), ["report-small.txt"] = "x", ["report-folder/inner.txt"] = "x",
        });
        File.SetLastWriteTime(fixture.At("report-old.pdf"), DateTime.Now.AddDays(-40));
        File.SetLastWriteTime(fixture.At("report-pic.png"), new DateTime(2020, 2, 10, 15, 0, 0));
        File.SetLastWriteTime(fixture.At("report-small.txt"), DateTime.Now.AddDays(-10));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Type(app, "report");
            await app.WaitUntilStateAsync("all of them", s => Found(s, 6));

            // kind
            await Filters(app, "kind:pdf");
            var state = await app.WaitUntilStateAsync("two pdfs", s => Found(s, 2));
            Assert.Equal(["report-new.pdf", "report-old.pdf"], Names(await app.WaitUntilAsync("rows", e => e.EntryNames().Count == 2)));
            Assert.EndsWith(" · PDFs", Pane(state).GetProperty("status").GetString());
            await Filters(app, "kind:folder");
            await app.WaitUntilStateAsync("the folder", s => Found(s, 1));
            Assert.Equal(["report-folder"], Names(await app.WaitUntilAsync("row", e => e.EntryNames().Count == 1)));

            // date
            await Filters(app, "modified:last7Days");
            await app.WaitUntilStateAsync("this week's: the new pdf, the big one, the folder", s => Found(s, 3));
            await Filters(app, "modified:last30Days");
            await app.WaitUntilStateAsync("not the old pdf or the 2020 picture", s => Found(s, 4));
            await Filters(app, "modified:custom:2020-02-10:2020-02-10");
            await app.WaitUntilStateAsync("a custom day", s => Found(s, 1));
            Assert.Equal(["report-pic.png"], Names(await app.WaitUntilAsync("row", e => e.EntryNames().Count == 1)));

            // size
            await Filters(app, "size:largerThan:1:megabytes");
            await app.WaitUntilStateAsync("the big one", s => Found(s, 1));
            Assert.Equal(["report-big.txt"], Names(await app.WaitUntilAsync("row", e => e.EntryNames().Count == 1)));
            await Filters(app, "size:smallerThan:1:kilobytes");
            await app.WaitUntilStateAsync("the tiny one (a folder has no size)", s => Found(s, 1));

            // all together: AND
            await Filters(app, "kind:document", "size:largerThan:1:megabytes", "modified:today");
            state = await app.WaitUntilStateAsync("one", s => Found(s, 1));
            Assert.Equal("1 result in " + Path.GetFileName(fixture.Path) + " and below · Documents · larger than 1 MB · today", Pane(state).GetProperty("status").GetString());
            app.Screenshot("w_18-search-filters");

            // ending the search keeps them for the next one
            await Type(app, "");
            await app.WaitUntilStateAsync("no search", s => !Searching(s));
            state = await app.StateAsync();
            Assert.Equal(3, Pane(state).GetProperty("defaults").GetProperty("filters").GetArrayLength());
            await Type(app, "report");
            await app.WaitUntilStateAsync("the same filters", s => Found(s, 1) && Pane(s).GetProperty("filters").GetArrayLength() == 3);

            // clearing is a command too
            Assert.True(await app.CommandAsync("search.filters.clear"));
            await app.WaitUntilStateAsync("all of them again", s => Found(s, 6));
        });
    }

    [Fact]
    public async Task TheStripAddsChangesAndRemovesFiltersAndNeverWidensTheWindow()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["data-small.txt"] = "x", ["data-big.txt"] = Fixture.Bytes(2_000_000), ["data-pic.png"] = Fixture.Bytes(2_000_000),
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.Null((await app.WaitUntilAsync("nothing yet", e => e.WithId("search.filter.add") == null)).WithId("search.bar"));
            await Type(app, "data");
            await app.WaitUntilStateAsync("three", s => Found(s, 3));
            await app.WaitForElementAsync("search.filter.add");
            Assert.Equal("name", Feature(await app.StateAsync()).GetProperty("bar").GetProperty("match").GetString());

            // Add filter: Kind, then Date modified, then Size; then there is no attribute left
            await app.InvokeAsync("search.filter.add");
            await app.WaitForElementAsync("search.filter.attribute:0");
            var state = await app.WaitUntilStateAsync("a kind row (Image)", s => Found(s, 1) && Pane(s).GetProperty("filters")[0].GetString() == "kind:image");
            Assert.Equal(1, Feature(state).GetProperty("bar").GetProperty("rows").GetInt32());
            await app.InvokeAsync("search.filter.add");
            await app.InvokeAsync("search.filter.add");
            state = await app.WaitUntilStateAsync("three rows", s => Feature(s).GetProperty("bar").GetProperty("rows").GetInt32() == 3);
            Assert.False(Feature(state).GetProperty("bar").GetProperty("addEnabled").GetBoolean());
            Assert.Equal(["kind:image", "modified:last7Days", "size:largerThan:1:megabytes"], Pane(state).GetProperty("filters").EnumerateArray().Select(f => f.GetString()).ToList());
            await app.WaitUntilStateAsync("the picture", s => Found(s, 1));

            // the amount: typing restarts the search at once
            await app.WaitForElementAsync("search.filter.amount:2");
            app.SetText("search.filter.amount:2", "3");
            await app.WaitUntilStateAsync("nothing over 3 MB", s => Found(s, 0) && Pane(s).GetProperty("filters")[2].GetString() == "size:largerThan:3:megabytes");
            app.SetText("search.filter.amount:2", "1,5");
            await app.WaitUntilStateAsync("1.5 MB", s => Found(s, 1) && Pane(s).GetProperty("filters")[2].GetString() == "size:largerThan:1.5:megabytes");
            Assert.Equal("1,5", app.Value("search.filter.amount:2")); // the box keeps what was typed

            // remove the Kind row
            await app.InvokeAsync("search.filter.remove:0");
            state = await app.WaitUntilStateAsync("the kind row is gone", s => Pane(s).GetProperty("filters").GetArrayLength() == 2 && Found(s, 2));
            Assert.Equal(["data-big.txt", "data-pic.png"], Names(await app.WaitUntilAsync("rows", e => e.EntryNames().Count == 2)));
            Assert.True(Feature(state).GetProperty("bar").GetProperty("addEnabled").GetBoolean());

            // the strip is as wide as the window, never wider (it scrolls its rows sideways)
            var elements = await app.WaitUntilAsync("the strip", e => e.WithId("search.bar") != null);
            var bar = elements.WithId("search.bar")!;
            var edge = elements.Where(e => !e.Id.StartsWith("search.", StringComparison.Ordinal) && e.Bounds.Width > 0).Max(e => e.Bounds.Right);
            output.WriteLine($"strip {bar.Bounds.Left:0}..{bar.Bounds.Right:0}, the rest of the window ends at {edge:0}");
            Assert.True(bar.Bounds.Right <= edge + 1);
            app.Screenshot("w_18-search-strip");
        });
    }

    [Fact]
    public async Task EveryChangeIsACommandInTheEditMenu()
    {
        using var fixture = Tree();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Type(app, "needle");
            await app.WaitUntilStateAsync("results", s => Found(s, 1));
            var menu = await app.MenuAsync(["Edit", "Search by", "Name and contents"]);
            Assert.True(menu.Found && menu.Performed);
            await app.WaitUntilStateAsync("contents", s => Found(s, 3));
            Assert.True((await app.MenuAsync(["Edit", "Search by", "Name and contents"], perform: false)).Checked);
            Assert.True((await app.MenuAsync(["Edit", "Add search filter"])).Performed);
            await app.WaitUntilStateAsync("a kind filter", s => Pane(s).GetProperty("filters").GetArrayLength() == 1 && Found(s, 0));
            Assert.True((await app.MenuAsync(["Edit", "Clear search filters"])).Performed);
            await app.WaitUntilStateAsync("cleared", s => Pane(s).GetProperty("filters").GetArrayLength() == 0 && Found(s, 3));
            Assert.True((await app.MenuAsync(["Edit", "Search by", "Name"])).Performed);
            await app.WaitUntilStateAsync("names", s => Found(s, 1));
        });
    }

    [Fact]
    public async Task ThisPcWithContentsSearchesTheStandInFolder()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["here.txt"] = "no" });
        using var pc = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Elsewhere/memo.txt"] = "remember the NEEDLE please", ["Elsewhere/photo.png"] = "needle", ["unrelated.txt"] = "x",
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("search.scope.pc"));
            Assert.True(await app.CommandAsync("search.match.contents"));
            await Type(app, "needle");
            var state = await app.WaitUntilStateAsync("the stand-in's text hit", s => Found(s, 1));
            Assert.Equal(["memo.txt"], Names(await app.WaitUntilAsync("row", e => e.EntryNames().Count == 1)));
            state = await app.WaitUntilStateAsync("its snippet", s => Snippets(s).TryGetValue("memo.txt", out var m) && m.Found == "remember the NEEDLE please");
        }, env: new Dictionary<string, string> { ["SE_SEARCH_ROOT"] = pc.Path });
    }

    [Fact]
    public async Task TwentyThousandFilesStayResponsiveWhenTheirTextIsSearched()
    {
        var count = int.TryParse(Environment.GetEnvironmentVariable("SE_BENCH_FILES"), out var n) ? n : 20_000;
        using var fixture = Fixture.Make(prefix: "se-bench");
        var clock = Stopwatch.StartNew();
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = 8 }, i =>
        {
            var folder = fixture.At("d" + i % 100);
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, $"file-{i:000000}.txt"),
                $"line one of file {i}\nsome ordinary words go here and there\n{(i % 10 == 0 ? "the rare marker zebrafish appears" : "nothing special")}\n");
        });
        output.WriteLine($"{count} files made in {clock.Elapsed.TotalSeconds:0} s");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitUntilStateAsync("listed", s => s.Pane.LoadState == "loaded");
            await Task.Delay(1500);
            var seen = app.LogLines().Count;
            int Stall(string what)
            {
                var lines = app.LogLines();
                var longest = lines.Skip(seen).Where(l => l.StartsWith("stall ", StringComparison.Ordinal))
                    .Select(l => int.Parse(l[6..], CultureInfo.InvariantCulture)).DefaultIfEmpty(0).Max();
                output.WriteLine($"{what}: longest UI stall {(longest == 0 ? "under 50" : longest.ToString(CultureInfo.InvariantCulture))} ms");
                seen = lines.Count;
                return longest;
            }

            Assert.True(await app.CommandAsync("search.match.contents"));
            var search = Stopwatch.StartNew();
            await Type(app, "zebrafish");
            var state = await app.WaitUntilStateAsync("every marker found", s => Found(s, count / 10), TimeSpan.FromSeconds(180));
            output.WriteLine($"{count} files read in {search.Elapsed.TotalSeconds:0.0} s, {count / 10} hits, {Pane(state).GetProperty("scanned").GetInt32()} folders");
            var stall = Stall("a contents search");
            Assert.True(stall < 700, $"searching inside files stalled the UI {stall} ms");

            // a filter restarts it at once, and so does narrowing the text
            await Filters(app, "kind:document", "size:smallerThan:1:kilobytes");
            await app.WaitUntilStateAsync("filtered", s => Found(s, count / 10), TimeSpan.FromSeconds(180));
            app.SetText("search.field", "zebrafish appears");
            await app.WaitUntilStateAsync("narrowed", s => Found(s, count / 10), TimeSpan.FromSeconds(180));
            var narrowing = Stall("filter and narrowing");
            Assert.True(narrowing < 700, $"narrowing stalled the UI {narrowing} ms");
            app.Screenshot("w_18-search-20000");
        });
    }
}
