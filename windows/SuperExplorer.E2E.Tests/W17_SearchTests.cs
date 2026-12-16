using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_17 · Search this folder and below. Fixtures only; "This PC" searches a fixture folder (SE_SEARCH_ROOT), never the real index.
/// The text goes into the box through UI Automation, so no keyboard is needed (the real Ctrl+F / Esc test is the last one).
/// </summary>
public class W17_SearchTests(ITestOutputHelper output)
{
    private static string Row(string path) => "entry:" + path;

    private static JsonElement Pane(AppState state) => state.Feature("search").GetProperty("pane");
    private static JsonElement List(AppState state) => state.Feature("search").GetProperty("list");

    private static bool Searching(AppState state) => Pane(state).GetProperty("active").GetBoolean();
    private static int Count(AppState state) => Pane(state).GetProperty("count").GetInt32();

    /// <summary>The search has said its last word: this many hits, no walk under way.</summary>
    private static bool Found(AppState state, int count) =>
        Searching(state) && !Pane(state).GetProperty("running").GetBoolean() && Count(state) == count && state.Pane.LoadState == "loaded";

    private static Task Closed(SuperExplorerApp app) => app.WaitUntilStateAsync(
        "no search", s => !Searching(s) && !Pane(s).GetProperty("overridden").GetBoolean());

    private static List<string> Names(IReadOnlyList<UIElement> elements) => elements.EntryNames().Order(StringComparer.Ordinal).ToList();

    private static async Task Type(SuperExplorerApp app, string text)
    {
        await app.WaitForElementAsync("search.field");
        app.SetText("search.field", text);
    }

    private static Fixture Tree() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Résumé.docx"] = "x", ["sub/RESUME-old.txt"] = "x", ["sub/deeper/notes.txt"] = "x", ["sub/deeper/résumé draft.md"] = "x",
        ["node_modules/pkg/resume-lib.js"] = "x", [".git/resume.cfg"] = "x", ["bin/resume.dll"] = "x", ["Other/readme.txt"] = "x",
    });

    [Fact]
    public async Task TypingSearchesBelowTheFolderAndHighlightsTheMatch()
    {
        using var fixture = Tree();
        using var pc = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Elsewhere/resume-elsewhere.txt"] = "x", ["unrelated.txt"] = "x" });
        var other = fixture.At("Other");
        var name = Path.GetFileName(fixture.Path);
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.SelectAsync(Row(other));
            await app.WaitUntilStateAsync("Other selected", s => s.Pane.SelectedNames.SequenceEqual(["Other"]));

            await Type(app, "resume");
            var state = await app.WaitUntilStateAsync("three results", s => Found(s, 3));
            var elements = await app.WaitUntilAsync("their rows", e => e.EntryNames().Count == 3);
            Assert.Equal(["RESUME-old.txt", "Résumé.docx", "résumé draft.md"], Names(elements));
            Assert.NotNull(elements.WithId("column:folder"));
            Assert.Equal($"3 results in {name} and below", elements.Text("status.search"));
            Assert.Equal("3 items", elements.Text("status.item-count"));

            // where each hit lives, and the part of the name that matched in bold
            state = await app.WaitUntilStateAsync("the matches in bold",
                s => List(s).GetProperty("rows").EnumerateArray().Count(r => r.GetProperty("bold").GetArrayLength() > 0) == 3);
            var rows = List(state).GetProperty("rows").EnumerateArray().ToDictionary(
                r => r.GetProperty("name").GetString()!, r => (Where: r.GetProperty("where").GetString(),
                Bold: r.GetProperty("bold").EnumerateArray().Select(b => b.GetString()).ToList()));
            Assert.Equal(name + @"\sub", rows["RESUME-old.txt"].Where);
            Assert.Equal(name + @"\sub\deeper", rows["résumé draft.md"].Where);
            Assert.Equal(name, rows["Résumé.docx"].Where);
            Assert.Equal(["RESUME"], rows["RESUME-old.txt"].Bold);
            Assert.Equal(["résumé"], rows["résumé draft.md"].Bold);
            Assert.Equal(["Résumé"], rows["Résumé.docx"].Bold);
            app.Screenshot("w_17-search");

            // the heavy folders come in when the switch goes off
            Assert.True(await app.CommandAsync("search.skip-heavy"));
            await app.WaitUntilStateAsync("six", s => Found(s, 6));
            Assert.Equal(["resume-lib.js", "resume.cfg", "resume.dll"],
                Names(await app.WaitUntilAsync("six rows", e => e.EntryNames().Count == 6)).Where(n => n.StartsWith("resume.", StringComparison.Ordinal) || n == "resume-lib.js").ToList());
            Assert.True(await app.CommandAsync("search.skip-heavy"));
            await app.WaitUntilStateAsync("three again", s => Found(s, 3));

            // this folder only
            Assert.True(await app.CommandAsync("search.scope.folder"));
            await app.WaitUntilStateAsync("one", s => Found(s, 1));
            Assert.Equal(["Résumé.docx"], Names(await app.WaitUntilAsync("one row", e => e.EntryNames().Count == 1)));

            Assert.True(await app.CommandAsync("search.scope.subfolders"));
            await app.WaitUntilStateAsync("three", s => Found(s, 3));
        }, env: new Dictionary<string, string> { ["SE_SEARCH_ROOT"] = pc.Path });
    }

    [Fact]
    public async Task ThisPcSearchesTheStandInFolderNotTheRealIndex()
    {
        using var fixture = Tree();
        using var pc = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Elsewhere/resume-elsewhere.txt"] = "x", ["unrelated.txt"] = "x" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("search.scope.pc"));
            await Type(app, "resume");
            var state = await app.WaitUntilStateAsync("the stand-in's hit", s => Found(s, 1));
            Assert.Equal(["resume-elsewhere.txt"], Names(await app.WaitUntilAsync("its row", e => e.EntryNames().Count == 1)));
            Assert.Equal(pc.At("Elsewhere"), List(state).GetProperty("rows")[0].GetProperty("where").GetString());
            Assert.Equal("1 result on this PC", Pane(state).GetProperty("status").GetString());
        }, env: new Dictionary<string, string> { ["SE_SEARCH_ROOT"] = pc.Path });
    }

    [Fact]
    public async Task BackAnEmptiedBoxAndNavigatingEndTheSearchAndBringTheFolderBack()
    {
        using var fixture = Tree();
        var other = fixture.At("Other");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.SelectAsync(Row(other));
            await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.SequenceEqual(["Other"]));
            var history = (await app.StateAsync()).Pane.HistoryIndex;

            // Back
            await Type(app, "resume");
            await app.WaitUntilStateAsync("results", s => Found(s, 3));
            Assert.True(await app.CommandAsync("go.back"));
            await Closed(app);
            var back = await app.WaitUntilStateAsync("the folder, with its selection",
                s => s.Pane.Path == fixture.Path && s.Pane.SelectedNames.SequenceEqual(["Other"]) && s.Pane.LoadState == "loaded");
            Assert.Equal(history, back.Pane.HistoryIndex);
            var elements = await app.WaitUntilAsync("the folder's rows", e => e.EntryNames().Count == 6 && e.WithId("column:folder") == null);
            Assert.Contains("Other", elements.EntryNames());
            Assert.Equal("", app.Value("search.field"));

            // an emptied box
            await Type(app, "resume");
            await app.WaitUntilStateAsync("results", s => Found(s, 3));
            await app.WaitUntilAsync("a result", e => e.EntryNames().Count == 3);
            await app.SelectAsync(Row(fixture.At(@"sub\RESUME-old.txt")));
            await Type(app, "");
            await Closed(app);
            // the hit below the folder is not in it: the selection from before comes back
            await app.WaitUntilStateAsync("the old selection", s => s.Pane.SelectedNames.SequenceEqual(["Other"]));

            // a hit directly in the folder stays selected
            await Type(app, "resume");
            await app.WaitUntilStateAsync("results", s => Found(s, 3));
            await app.WaitUntilAsync("rows", e => e.EntryNames().Count == 3);
            await app.SelectAsync(Row(fixture.At("Résumé.docx")));
            Assert.True(await app.CommandAsync("search.cancel"));
            await Closed(app);
            await app.WaitUntilStateAsync("it stays", s => s.Pane.SelectedNames.SequenceEqual(["Résumé.docx"]));
            Assert.Equal("", app.Value("search.field"));

            // going up ends it too
            await Type(app, "resume");
            await app.WaitUntilStateAsync("results", s => Found(s, 3));
            Assert.True(await app.CommandAsync("go.enclosing"));
            await Closed(app);
            await app.WaitUntilStateAsync("the parent, with the folder we came from selected",
                s => s.Pane.Path == Path.GetDirectoryName(fixture.Path) && s.Pane.SelectedNames.SequenceEqual([Path.GetFileName(fixture.Path)]));
            Assert.Equal("", app.Value("search.field"));
        });
    }

    [Fact]
    public async Task ResultsCanBeOpenedCopiedRenamedAndDeletedAndFollowTheDisk()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["a/needle-one.txt"] = "1", ["b/c/needle-two.txt"] = "2", ["needle-three.txt"] = "3", ["other.txt"] = "x",
        });
        var one = fixture.At(@"a\needle-one.txt");
        var two = fixture.At(@"b\c\needle-two.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Type(app, "needle");
            await app.WaitUntilStateAsync("three", s => Found(s, 3));
            await app.WaitUntilAsync("rows", e => e.EntryNames().Count == 3);

            // open: a double-click opens what it is on
            await app.DoubleClickAsync(Row(one));
            await app.WaitUntilStateAsync("opened", s => s.App.Opened.Contains(one));

            // copy
            await app.SelectAsync(Row(two));
            await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.SequenceEqual(["needle-two.txt"]));
            Assert.True(await app.CommandAsync("edit.copy"));
            await app.WaitUntilStateAsync("copied", s => s.App.Clipboard is { Paths: [var p] } && p == two);

            // rename: the result follows (the old name is gone, the new one matches too)
            Assert.True(await app.CommandAsync("file.rename"));
            await app.WaitUntilStateAsync("naming", s => s.Feature("fileops").GetProperty("rename").ValueKind == JsonValueKind.Object);
            app.SetText("rename.box", "needle-2.txt");
            app.PostKey("enter");
            await app.WaitUntilAsync("renamed in the results", e => e.EntryNames().Order().SequenceEqual(["needle-2.txt", "needle-one.txt", "needle-three.txt"]));
            Assert.True(File.Exists(fixture.At(@"b\c\needle-2.txt")));
            await app.WaitUntilStateAsync("still searching", s => Found(s, 3));

            // delete: the Recycle Bin (a folder under test); the hit leaves the results
            await app.SelectAsync(Row(one));
            await app.WaitUntilStateAsync("selected one", s => s.Pane.SelectedNames.SequenceEqual(["needle-one.txt"]));
            Assert.True(await app.CommandAsync("file.delete"));
            await app.WaitUntilAsync("gone from the results", e => e.EntryNames().Order().SequenceEqual(["needle-2.txt", "needle-three.txt"]));
            Assert.False(File.Exists(one));
        });
    }

    [Fact]
    public async Task ResultsAreCappedAtFiveThousandWithANote()
    {
        using var fixture = Fixture.Make(prefix: "se-cap");
        Parallel.For(0, 5_200, i =>
        {
            Directory.CreateDirectory(fixture.At("d" + i % 20));
            File.Create(fixture.At($"d{i % 20}\\match-{i}.txt")).Dispose();
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Type(app, "match");
            var state = await app.WaitUntilStateAsync("the cap", s => Found(s, 5_000), TimeSpan.FromSeconds(60));
            Assert.True(Pane(state).GetProperty("truncated").GetBoolean());
            var elements = await app.WaitUntilAsync("the note", e => e.Text("status.search")?.StartsWith("Showing the first 5,000 results", StringComparison.Ordinal) == true);
            Assert.Equal("5,000 items", elements.Text("status.item-count"));
        });
    }

    [Fact]
    public async Task EveryKeystrokeCancelsTheWalkBeforeAndTwentyThousandFilesStayResponsive()
    {
        var count = int.TryParse(Environment.GetEnvironmentVariable("SE_BENCH_FILES"), out var n) ? n : 20_000;
        using var fixture = Fixture.Make(prefix: "se-bench");
        var clock = Stopwatch.StartNew();
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = 8 }, i =>
        {
            var folder = fixture.At("d" + i % 100);
            Directory.CreateDirectory(folder);
            File.Create(Path.Combine(folder, $"{(i % 10 == 0 ? "report" : "file")}-{i:000000}.txt")).Dispose();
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

            // keystrokes in a row: each one stops the walk of the one before
            var typing = Stopwatch.StartNew();
            foreach (var text in new[] { "f", "fi", "fil", "file" }) { app.SetText("search.field", text); await Task.Delay(20); }
            var state = await app.WaitUntilStateAsync("the cap of file", s => Found(s, 5_000), TimeSpan.FromSeconds(90));
            output.WriteLine($"{count} files, 'file': {typing.ElapsedMilliseconds} ms to the last of 5,000 results, {Pane(state).GetProperty("scanned").GetInt32()} folders, {Pane(state).GetProperty("started").GetInt32()} walks started, {Pane(state).GetProperty("cancelled").GetInt32()} cancelled");
            Assert.True(Pane(state).GetProperty("cancelled").GetInt32() >= 1, "no walk was cancelled by a keystroke");
            var capped = Stall("a capped search");
            Assert.True(capped < 700, $"searching stalled the UI {capped} ms");

            // a search with fewer hits, all of them found
            app.SetText("search.field", "report");
            state = await app.WaitUntilStateAsync("2,000 reports", s => Found(s, count / 10), TimeSpan.FromSeconds(90));
            Assert.Equal(100, Pane(state).GetProperty("scanned").GetInt32() - 1);
            var reports = Stall("2,000 reports");
            Assert.True(reports < 700, $"searching stalled the UI {reports} ms");

            // typing on in the box while it is busy
            app.SetText("search.field", "report-0001");
            await app.WaitUntilStateAsync("ten", s => Found(s, 10));
            var narrowing = Stall("narrowing");
            Assert.True(narrowing < 700, $"narrowing stalled the UI {narrowing} ms");
            app.Screenshot("w_17-search-20000");
        });
    }

    [Fact]
    public async Task CtrlFTypingAndEscWithTheRealKeyboard()
    {
        using var fixture = Tree();
        var other = fixture.At("Other");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.SelectAsync(Row(other));
            await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.SequenceEqual(["Other"]));
            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("ctrl+f");
                await app.WaitUntilStateAsync("the box has the keyboard", s => s.Feature("search").GetProperty("boxFocused").GetBoolean());
                await app.TypeAsync("resume");
                await app.WaitUntilStateAsync("results", s => Found(s, 3));
                Assert.Equal("resume", app.Value("search.field"));
                await app.KeyAsync("escape");
                await Closed(app);
                await app.WaitUntilStateAsync("the folder, its selection, the keyboard in the files",
                    s => s.Pane.SelectedNames.SequenceEqual(["Other"]) && !s.Feature("search").GetProperty("boxFocused").GetBoolean());
                Assert.Equal("", app.Value("search.field"));
            });
        });
    }
}
