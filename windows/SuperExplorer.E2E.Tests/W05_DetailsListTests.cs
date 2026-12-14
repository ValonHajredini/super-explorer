using System.Diagnostics;
using System.Globalization;
using System.Text.RegularExpressions;
using System.Windows.Automation;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_05 · A details list you can sort, read and select fast. Nothing here moves the mouse or types: the drag of the selection
/// rectangle, Home and the header's menu go through the app's test seam (<c>list.test</c>), everything else through UI Automation.
/// </summary>
public class W05_DetailsListTests(ITestOutputHelper output)
{
    private const string LongName = "a very long file name that cannot possibly fit into the name column of a window of the usual size, not even half of it.txt";

    private static bool Lists(IReadOnlyList<UIElement> elements, params string[] names) => elements.EntryNames().SequenceEqual(names);

    private static List<string> Selected(IReadOnlyList<UIElement> elements) =>
        elements.Where(e => e.Id.StartsWith("entry:", StringComparison.Ordinal) && e.IsSelected).Select(e => e.Name).ToList();

    private static List<string> Columns(IReadOnlyList<UIElement> elements) =>
        elements.Where(e => e.Id.StartsWith("column:", StringComparison.Ordinal)).OrderBy(e => e.Bounds.Left).Select(e => e.Id[7..]).ToList();

    /// <summary>
    /// Opens a menu and presses one of its lines. A menu that something else on this PC dismissed before the line was read
    /// (a popup closes when another window takes over) is opened again.
    /// </summary>
    private static async Task Choose(SuperExplorerApp app, Func<Task> open, string line)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                await open();
                await app.WaitUntilAsync("the line " + line, e => e.WithId(line) != null, TimeSpan.FromSeconds(3));
                await app.InvokeAsync(line);
                return;
            }
            catch (Exception error) when (attempt < 4 && error is E2EException or ElementNotAvailableException) { }
        }
    }

    private static Task FromMenuBar(SuperExplorerApp app, string menu, string line, string? submenu = null) => Choose(app, async () =>
    {
        await app.InvokeAsync(menu);
        if (submenu != null) await app.ExpandAsync(submenu);
    }, line);

    private static Task FromHeader(SuperExplorerApp app, string column, string line) =>
        Choose(app, () => Seam(app, "header-menu " + column), line);

    private static int commands;

    /// <summary>Sends a step to the app's test seam and waits until it was done. Returns the log line that answers.</summary>
    private static async Task<string> Seam(SuperExplorerApp app, string command)
    {
        // the same text twice would not count as a change
        var text = command + new string(' ', 1 + Interlocked.Increment(ref commands) % 7);
        var before = app.LogLines().Count(l => l.StartsWith("test ", StringComparison.Ordinal));
        app.SetText("list.test", text);
        await app.WaitUntilAsync($"the seam to do \"{command}\"", _ => app.LogLines().Count(l => l.StartsWith("test ", StringComparison.Ordinal)) > before);
        return app.LogLines().Last(l => l.StartsWith("test ", StringComparison.Ordinal));
    }

    [Fact]
    public async Task SortsShowsAndHidesColumnsAndRemembersThemPerFolder()
    {
        using var home = Fixture.MakeHome();
        using var userData = Fixture.Make(prefix: "se-userdata");
        home.Write("Desktop/big.txt", new byte[9000]);
        home.Write("Desktop/middle.md", new byte[5000]);
        home.Write("Desktop/small.txt", new byte[10]);
        home.MakeFolder("Desktop/Folder");
        home.Write("Desktop/" + LongName, new byte[100]);
        home.Write("Documents/b.txt", new byte[10]);
        home.Write("Documents/a.txt", new byte[20]);
        var desktop = home.At("Desktop");

        await SuperExplorerApp.WithAppAsync(desktop, async app =>
        {
            var elements = await app.WaitUntilAsync("by name", e => Lists(e, "Folder", LongName, "big.txt", "middle.md", "small.txt"));
            Assert.Equal(["name", "date", "kind", "size"], Columns(elements));

            // a cut-off name has a tooltip (and says it to Narrator); a short one has none
            await app.WaitUntilAsync("the long name's tooltip", _ => app.HelpText("entry:" + home.At("Desktop/" + LongName)) == LongName);
            Assert.Equal("", app.HelpText("entry:" + home.At("Desktop/big.txt")));
            app.Screenshot("w_05-details-list");

            // a header click sorts, a second one reverses
            await app.InvokeAsync("column:size");
            await app.WaitUntilAsync("biggest first", e => Lists(e, "big.txt", "middle.md", LongName, "small.txt", "Folder"));
            Assert.Equal("Sorted descending", app.HelpText("column:size"));
            await app.InvokeAsync("column:size");
            await app.WaitUntilAsync("smallest first", e => Lists(e, "Folder", "small.txt", LongName, "middle.md", "big.txt"));
            Assert.Equal("Sorted ascending", app.HelpText("column:size"));

            // the header's right-click menu: hide, move, fit
            await FromHeader(app, "size", "header-menu:kind");
            await app.WaitUntilAsync("Type hidden", e => Columns(e).SequenceEqual(["name", "date", "size"]));
            await FromHeader(app, "size", "header-menu:move-left");
            await app.WaitUntilAsync("Size moved left", e => Columns(e).SequenceEqual(["name", "size", "date"]));

            // View ▸ Columns shows one; View ▸ Sort by sorts
            await FromMenuBar(app, "menu.view", "command:list.column.created", "menu.view.columns");
            await app.WaitUntilAsync("Date created shown", e => Columns(e).Contains("created"));

            // resize (what dragging the line does), then fit to the names
            app.SetRange("column-grip:name", 200);
            var narrow = (await app.WaitUntilAsync("narrow", _ => app.Range("column-grip:name") == 200)).WithId("column:name")!.Bounds.Width;
            await FromHeader(app, "name", "header-menu:fit");
            await app.WaitUntilAsync("fitted", e => app.Range("column-grip:name") > 500);
            Assert.True(app.Element("column:name")!.Bounds.Width > narrow);
            app.SetRange("column-grip:name", 250);
            await app.WaitUntilAsync("250", _ => app.Range("column-grip:name") == 250);

            // a folder nobody touched starts with the last choices
            await app.SelectAsync("sidebar:" + home.At("Documents"));
            await app.WaitUntilAsync("Documents by size", e => Lists(e, "b.txt", "a.txt") && Columns(e).SequenceEqual(["name", "size", "created", "date"]));
            await app.InvokeAsync("column:name");
            await app.WaitUntilAsync("Documents by name", e => Lists(e, "a.txt", "b.txt"));

            // and the first folder keeps its own
            await app.SelectAsync("sidebar:" + desktop);
            await app.WaitUntilAsync("Desktop still by size", e => Lists(e, "Folder", "small.txt", LongName, "middle.md", "big.txt"));
        }, home: home.Path, userData: userData.Path);

        // and after a restart
        await SuperExplorerApp.WithAppAsync(desktop, async app =>
        {
            var elements = await app.WaitUntilAsync("Desktop by size", e => Lists(e, "Folder", "small.txt", LongName, "middle.md", "big.txt"));
            Assert.Equal(["name", "size", "created", "date"], Columns(elements));
            Assert.Equal(250, app.Range("column-grip:name"));
            await app.SelectAsync("sidebar:" + home.At("Documents"));
            await app.WaitUntilAsync("Documents by name", e => Lists(e, "a.txt", "b.txt"));
        }, home: home.Path, userData: userData.Path);
    }

    [Fact]
    public async Task SelectsAndKeepsSelectionAndScrollWhenTheFolderChanges()
    {
        var files = Enumerable.Range(1, 200).ToDictionary(i => $"file{i}.txt", _ => (Fixture.Item)"x");
        using var fixture = Fixture.Make(files);
        string Row(int i) => "entry:" + fixture.At($"file{i}.txt");

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitUntilAsync("the files", e => e.WithId(Row(1)) != null);
            // the first row may have the keyboard without being selected: Home selects it
            app.PostKey(ListPatterns.Home);
            await app.WaitUntilAsync("Home on the first row", e => Selected(e).SequenceEqual(["file1.txt"]));

            // one row, then another added to it (as Ctrl+click)
            await app.SelectAsync(Row(2));
            app.AddToSelection(Row(4));
            var elements = await app.WaitUntilAsync("two selected", e => Selected(e).SequenceEqual(["file2.txt", "file4.txt"]));
            app.RemoveFromSelection(Row(2));
            await app.WaitUntilAsync("one selected", e => Selected(e).SequenceEqual(["file4.txt"]));

            // the keys, as the stock list handles them: Home and End select, the arrows move the selection
            app.PostKey(ListPatterns.Home);
            await app.WaitUntilAsync("Home", e => Selected(e).SequenceEqual(["file1.txt"]));
            app.PostKey(ListPatterns.Down);
            await app.WaitUntilAsync("down", e => Selected(e).SequenceEqual(["file2.txt"]));
            app.PostKey(ListPatterns.Down);
            app.PostKey(ListPatterns.Up);
            await app.WaitUntilAsync("down and up", e => Selected(e).SequenceEqual(["file2.txt"]));
            app.PostKey(ListPatterns.End);
            await app.WaitUntilAsync("End", e => Selected(e).SequenceEqual(["file200.txt"]));
            app.PostKey(ListPatterns.Home);
            await app.WaitUntilAsync("Home again", e => Selected(e).SequenceEqual(["file1.txt"]));

            // Edit ▸ Select all
            await FromMenuBar(app, "menu.edit", "command:edit.select-all");
            Assert.EndsWith("selected 0-199", (await Seam(app, "report")).Split(" offset")[0]);

            // the selection rectangle, from beside the names: coordinates are the list's own
            elements = app.Elements();
            var list = elements.WithId("list")!.Bounds;
            var first = elements.WithId(Row(1))!.Bounds;
            var scale = first.Height / 28;
            double Y(int row) => (first.Top - list.Top) / scale + (row - 1) * 28 + 14;
            var beside = 600.0;
            await Seam(app, $"press {beside:0} {Y(3):0} bg row replace");
            await Seam(app, $"move 100 {Y(5):0}");
            await Seam(app, "release");
            await app.WaitUntilAsync("rows 3 to 5", e => Selected(e).SequenceEqual(["file3.txt", "file4.txt", "file5.txt"]));
            // Ctrl toggles, Shift adds, Esc gives back what was there
            await Seam(app, $"press {beside:0} {Y(5):0} bg row toggle");
            await Seam(app, $"move 100 {Y(6):0}");
            await Seam(app, "release");
            await app.WaitUntilAsync("toggled", e => Selected(e).SequenceEqual(["file3.txt", "file4.txt", "file6.txt"]));
            await Seam(app, $"press {beside:0} {Y(8):0} bg row add");
            await Seam(app, $"move 100 {Y(9):0}");
            await Seam(app, "release");
            await app.WaitUntilAsync("added", e => Selected(e).SequenceEqual(["file3.txt", "file4.txt", "file6.txt", "file8.txt", "file9.txt"]));
            await Seam(app, $"press {beside:0} {Y(1):0} bg row replace");
            await Seam(app, $"move 100 {Y(2):0}");
            await Seam(app, "cancel");
            await app.WaitUntilAsync("given back", e => Selected(e).SequenceEqual(["file3.txt", "file4.txt", "file6.txt", "file8.txt", "file9.txt"]));
            // a press on a name is not a rectangle
            await Seam(app, $"press 40 {Y(1):0} file row replace");
            await Seam(app, $"move 100 {Y(2):0}");
            await Seam(app, "release");
            Assert.Contains("selected 2-3,5,7-8 ", await Seam(app, "report"));

            // scrolled down, with a selection: the folder changes on disk and nothing moves
            app.ScrollTo("list", 50);
            elements = await app.WaitUntilAsync("the middle", e => e.WithId(Row(1)) == null);
            var rows = elements.IdsWithPrefix("entry:");
            var middle = rows[rows.Count / 2];
            await app.SelectAsync(middle);
            elements = await app.WaitUntilAsync("selected", e => e.WithId(middle)?.IsSelected == true);
            var top = elements.WithId(middle)!.Bounds.Top;
            var percent = app.ScrollPercent("list");

            fixture.Write("file0.txt", "new, above everything on screen");
            File.Delete(fixture.At("file1.txt"));
            File.Delete(fixture.At("file2.txt"));
            fixture.Write("zzz.txt", "new, below");
            await Seam(app, "refresh");
            await app.WaitUntilAsync("the update in place", _ => app.LogLines().Any(l => l.StartsWith("list updated -2 +2", StringComparison.Ordinal)));
            elements = app.Elements();
            Assert.True(elements.WithId(middle)!.IsSelected);
            Assert.InRange(elements.WithId(middle)!.Bounds.Top, top - 29 * scale, top + 29 * scale);
            Assert.InRange(app.ScrollPercent("list"), percent - 2, percent + 2);

            // a changed file redraws in its row
            var changed = elements.WithId(middle)!.Name;
            File.WriteAllBytes(fixture.At(changed), new byte[300_000]);
            await Seam(app, "refresh");
            await app.WaitUntilAsync("the new size", e => e.Any(x => x.Name.EndsWith("KB", StringComparison.Ordinal) && x.Name.StartsWith("293", StringComparison.Ordinal)));
            Assert.True(app.Element(middle)!.IsSelected);
        });
    }

    /// <summary>
    /// The benchmark: 100,000 files (<c>SE_BENCH_FILES</c> overrides). The app measures itself — how long until the rows are
    /// painted, how long its UI thread ever stayed busy, how long the frames of a scroll took — and the test only reads its log.
    /// </summary>
    [Fact]
    public async Task AHundredThousandFiles()
    {
        var count = int.TryParse(Environment.GetEnvironmentVariable("SE_BENCH_FILES"), out var n) ? n : 100_000;
        using var fixture = Fixture.Make(prefix: "se-bench");
        var clock = Stopwatch.StartNew();
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = 8 },
            i => File.Create(fixture.At($"file{i + 1:000000}.{(i % 4) switch { 0 => "txt", 1 => "jpg", 2 => "pdf", _ => "dat" }}")).Dispose());
        output.WriteLine($"{count} files made in {clock.Elapsed.TotalSeconds:0} s");

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var seen = 0;
            async Task<string> Line(string start, int seconds = 60)
            {
                var limit = Stopwatch.StartNew();
                while (limit.Elapsed < TimeSpan.FromSeconds(seconds))
                {
                    var lines = app.LogLines();
                    for (var i = seen; i < lines.Count; i++)
                        if (lines[i].StartsWith(start, StringComparison.Ordinal)) return lines[i];
                    await Task.Delay(200);
                }
                throw new E2EException($"No log line \"{start}\"." + app.LogTail(40));
            }
            /* the longest time the UI thread did not answer since the last mark */
            int Mark(string what)
            {
                var lines = app.LogLines();
                var longest = lines.Skip(seen).Where(l => l.StartsWith("stall ", StringComparison.Ordinal))
                    .Select(l => int.Parse(l[6..], CultureInfo.InvariantCulture)).DefaultIfEmpty(0).Max();
                output.WriteLine($"{what}: longest UI stall {(longest == 0 ? "under 50" : longest.ToString(CultureInfo.InvariantCulture))} ms");
                seen = lines.Count;
                return longest;
            }
            int Milliseconds(string line, string before) =>
                int.Parse(Regex.Match(line, Regex.Escape(before) + @"(\d+)").Groups[1].Value, CultureInfo.InvariantCulture);

            var shown = await Line($"list shown {count} rows", 120);
            output.WriteLine(shown);
            await Task.Delay(1500);
            var opening = Mark("opening");

            // looked up before anything is measured
            var type = app.TextSetter("list.test");
            var sortByType = app.Presser("column:kind");
            await Task.Delay(1500);
            Mark("(the test looking up its controls)");

            type("bench-scroll");
            await Line("bench done", 120);
            foreach (var line in app.LogLines().Where(l => l.StartsWith("bench ", StringComparison.Ordinal))) output.WriteLine(line);
            var steady = app.LogLines().Last(l => l.StartsWith("bench steady", StringComparison.Ordinal));
            var jumps = app.LogLines().Last(l => l.StartsWith("bench jumps", StringComparison.Ordinal));
            var scrolling = Mark("scrolling");

            type("select-all");
            await Line("test select-all");
            await Task.Delay(1500);
            var selecting = Mark("select all");

            type("home");
            await Line("test home");
            await Task.Delay(1000);
            var home = Mark("Home");

            fixture.Write("file000000.txt", "one more");
            type("refresh");
            var updated = await Line("list updated -0 +1");
            output.WriteLine(updated);
            await Task.Delay(1500);
            var refreshing = Mark("refresh with one new file");

            type("end");
            await Line("test end");
            await Task.Delay(1000);
            var end = Mark("End");

            sortByType();
            await Task.Delay(4000);
            var sorting = Mark("sort by type");

            app.Screenshot("w_05-hundred-thousand");

            // the budget
            Assert.True(Milliseconds(shown, "rows, ") < 5_000, shown);
            Assert.True(opening < 1_000, $"opening stalled {opening} ms");
            Assert.True(Milliseconds(steady, "p50=") <= 34, steady);
            Assert.True(Milliseconds(steady, "max=") < 400, steady);
            Assert.True(Milliseconds(jumps, "max=") < 500, jumps);
            Assert.True(scrolling < 500, $"scrolling stalled {scrolling} ms");
            Assert.True(selecting < 700, $"select all stalled {selecting} ms");
            Assert.True(home < 500, $"Home stalled {home} ms");
            Assert.True(end < 500, $"End stalled {end} ms");
            Assert.True(refreshing < 500, $"a refresh stalled {refreshing} ms");
            Assert.True(sorting < 700, $"sorting stalled {sorting} ms");
        });
    }
}
