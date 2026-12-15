using System.Globalization;
using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_14 · A status bar that tells you everything. Fixtures and stand-in drives only; no mouse, no keyboard.</summary>
public class W14_StatusBarTests(ITestOutputHelper output)
{
    private const long Gb = 1L << 30;

    private static Fixture Drives() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Data (D)/.capacity"] = $"{182 * Gb} {476 * Gb}",
        ["Data (D)/Projects/Alpha/inner.txt"] = "x",
        ["Data (D)/Projects/Beta"] = Fixture.Dir,
        ["Data (D)/Projects/report.pdf"] = Fixture.Bytes(184 * 1024),
        ["Data (D)/Projects/notes.txt"] = Fixture.Bytes(1024),
        ["Data (D)/Projects/a.txt"] = "1", ["Data (D)/Projects/b.txt"] = "2", ["Data (D)/Projects/c.txt"] = "3",
        ["Stick/.capacity"] = $"{3 * Gb} {16 * Gb}", ["Stick/photo.jpg"] = "x",
    });

    private static Dictionary<string, string> Env(Fixture drives) => new() { ["SE_VOLUMES_DIR"] = drives.Path };

    private static JsonElement Bar(AppState state) => state.Feature("status-bar.details");
    private static string Text(AppState state, string name) => Bar(state).GetProperty(name).GetString()!;

    [Fact]
    public async Task SaysWhatIsThereAndWhereTheSelectionIs()
    {
        using var drives = Drives();
        var data = drives.At("Data (D)");
        var projects = drives.At("Data (D)/Projects");
        var report = drives.At("Data (D)/Projects/report.pdf");

        await SuperExplorerApp.WithAppAsync(projects, async app =>
        {
            var elements = await app.WaitUntilAsync("count and free space",
                e => e.Text("status.item-count") == "7 items" && e.Text("status.volume") == "Data (D) · 182 GB free");
            Assert.Null(elements.WithId("status.selection"));
            Assert.Null(elements.WithId("status.crumbs.name"));

            await app.SelectAsync("entry:" + report);
            elements = await app.WaitUntilAsync("the selection and its path", e =>
                e.Text("status.selection") == "1 selected (184 KB)" && e.Text("status.crumbs.name") == "report.pdf");
            Assert.NotNull(elements.WithId("status.crumb:" + projects));
            // the three regions stand beside each other
            var selection = elements.WithId("status.selection")!.Bounds;
            var name = elements.WithId("status.crumbs.name")!.Bounds;
            var volume = elements.WithId("status.volume")!.Bounds;
            Assert.True(selection.Right < name.Left && name.Right < volume.Left, $"{selection} {name} {volume}");
            app.Screenshot("w_14-status-bar");

            // a second item: sizes add up, there is no one path to show
            app.AddToSelection("entry:" + drives.At("Data (D)/Projects/notes.txt"));
            await app.WaitUntilAsync("two", e => e.Text("status.selection") == "2 selected (185 KB)" && e.WithId("status.crumbs.name") == null);

            // a folder has no size yet
            await app.SelectAsync("entry:" + drives.At("Data (D)/Projects/Beta"));
            await app.WaitUntilAsync("a folder", e => e.Text("status.selection") == "1 selected (—)" && e.Text("status.crumbs.name") == "Beta");

            // a crumb goes to its folder, with the folder we came from selected
            await app.InvokeAsync("status.crumb:" + data);
            await app.WaitUntilStateAsync("up", s => s.Pane.Path == data && s.Pane.SelectedNames.SequenceEqual(["Projects"]));
            await app.WaitUntilAsync("its bar", e => e.Text("status.item-count") == "2 items" && e.Text("status.crumbs.name") == "Projects");

            // another drive, other numbers
            await app.SelectAsync("sidebar:" + drives.At("Stick"));
            await app.WaitUntilAsync("the stick", e => e.Text("status.volume") == "Stick · 3 GB free");

            // each tab has its own, following its pane
            await app.SelectAsync("entry:" + drives.At("Stick/photo.jpg"));
            await app.WaitUntilAsync("a photo", e => e.Text("status.crumbs.name") == "photo.jpg");
            Assert.True(await app.CommandAsync("tab.new"));
            await app.WaitUntilAsync("a fresh tab", e => e.WithId("status.selection") == null && e.WithId("status.crumbs.name") == null
                                                         && e.Text("status.volume") == "Stick · 3 GB free");
            Assert.True(await app.CommandAsync("tab.previous"));
            await app.WaitUntilAsync("the first tab's again", e => e.Text("status.crumbs.name") == "photo.jpg");
        }, env: Env(drives));
    }

    [Fact]
    public async Task ANarrowWindowSaysItShorterAndNothingOverlaps()
    {
        using var drives = Drives();
        var projects = drives.At("Data (D)/Projects");
        var report = drives.At("Data (D)/Projects/report.pdf");

        await SuperExplorerApp.WithAppAsync(projects, async app =>
        {
            await app.WaitForElementAsync("entry:" + report);
            await app.SelectAsync("entry:" + report);
            var state = await app.WaitUntilStateAsync("the bar", s => Text(s, "selection") == "1 selected (184 KB)"
                && Text(s, "volume") != "");
            var frame = state.Window.Frame!;
            var scale = frame.Width / Bar(state).GetProperty("barWidth").GetDouble();

            async Task<AppState> Resize(int width)
            {
                await app.SendAsync("tabs.e2e-window", new Dictionary<string, object?>
                {
                    ["x"] = frame.X, ["y"] = frame.Y, ["width"] = width * scale, ["height"] = frame.Height,
                });
                await app.WaitUntilStateAsync($"the bar {width} wide",
                    s => Math.Abs(Bar(s).GetProperty("barWidth").GetDouble() - width) < 24);
                // the fit is queued behind the resize
                await app.SendAsync("idle");
                await app.SendAsync("idle");
                return await app.StateAsync();
            }

            var seen = new List<(string Left, string Right)>();
            var mostHidden = 0;
            for (var width = 1100; width >= 260; width -= 30)
            {
                var now = await Resize(width);
                var wording = (Text(now, "left"), Text(now, "right"));
                if (!seen.Contains(wording)) seen.Add(wording);
                var hidden = Bar(now).GetProperty("crumbs").GetProperty("hidden").GetInt32();
                mostHidden = Math.Max(mostHidden, hidden);

                var elements = app.Elements();
                var parts = new[] { "status.item-count", "status.selection", "status.crumbs.name", "status.volume" }
                    .Select(elements.WithId).Where(e => e != null && !e.Bounds.IsEmpty).Select(e => e!).ToList();
                for (var i = 1; i < parts.Count; i++)
                    Assert.True(parts[i - 1].Bounds.Right <= parts[i].Bounds.Left + 1,
                        $"at {width}: {parts[i - 1].Id} {parts[i - 1].Bounds} runs into {parts[i].Id} {parts[i].Bounds}");
                output.WriteLine($"{width}: {wording}, {hidden} folders hidden, \"{Text(now, "selection")}\" \"{Text(now, "volume")}\"");

                if (wording == ("short", "short"))
                {
                    Assert.Equal("1 sel.", Text(now, "selection"));
                    Assert.Equal("182 GB free", Text(now, "volume"));
                }
                if (wording == ("full", "short")) Assert.Equal("182 GB free", Text(now, "volume"));
                if (wording.Item2 == "hidden") Assert.Equal("", Text(now, "volume"));
                if (hidden > 0) Assert.NotNull(elements.WithId("status.crumbs.collapsed"));
            }
            Assert.Equal([("full", "full"), ("full", "short"), ("short", "short"), ("short", "hidden")], seen);
            Assert.True(mostHidden > 0, "the path never shortened");

            // fitting settles: it does not set itself off again
            await app.SendAsync("idle");
            var fits = Bar(await app.StateAsync()).GetProperty("fits").GetInt32();
            await Task.Delay(500); // (nothing to wait for: this is that nothing happens)
            Assert.Equal(fits, Bar(await app.StateAsync()).GetProperty("fits").GetInt32());

            // the folders behind the "…" are one click away. A menu that something else on this PC dismissed before its line
            // was chosen is opened again (as in W05)
            var chosen = "";
            for (var attempt = 1; chosen == ""; attempt++)
            {
                try
                {
                    await app.InvokeAsync("status.crumbs.collapsed");
                    var menu = await app.WaitUntilAsync(
                        "the menu", e => e.IdsWithPrefix("status.crumb-menu:").Count > 0, TimeSpan.FromSeconds(3));
                    var first = menu.IdsWithPrefix("status.crumb-menu:")[0];
                    await app.InvokeAsync(first);
                    chosen = first["status.crumb-menu:".Length..];
                }
                catch (Exception error) when (attempt < 4 && error is E2EException or System.Windows.Automation.ElementNotAvailableException) { }
            }
            await app.WaitUntilStateAsync("there", s => s.Pane.Path == chosen);

            // and wide again it says everything
            await Resize(1100);
            await app.WaitUntilStateAsync("long again", s => Text(s, "left") == "full" && Text(s, "right") == "full");
        }, env: Env(drives));
    }

    [Fact]
    public async Task ACommandHidesTheBarEverywhereAndItStaysHidden()
    {
        using var drives = Drives();
        using var userData = Fixture.Make(prefix: "se-userdata");
        var projects = drives.At("Data (D)/Projects");

        await SuperExplorerApp.WithAppAsync(projects, async app =>
        {
            await app.WaitUntilAsync("the bar", e => e.Text("status.item-count") == "7 items");
            Assert.True((await app.MenuAsync(["View", "Status bar"], perform: false)).Checked);
            Assert.True(await app.CommandAsync("tab.new"));
            Assert.True((await app.MenuAsync(["View", "Status bar"])).Performed);
            await app.WaitUntilAsync("gone", e => e.WithId("status.item-count") == null && e.WithId("status.volume") == null);
            Assert.False((await app.MenuAsync(["View", "Status bar"], perform: false)).Checked);
            // the other tab's went too
            Assert.True(await app.CommandAsync("tab.previous"));
            await app.WaitUntilAsync("gone there too", e => e.WithId("status.item-count") == null);
        }, userData: userData.Path, env: Env(drives));

        await SuperExplorerApp.WithAppAsync(projects, async app =>
        {
            var state = await app.StateAsync();
            Assert.True(Bar(state).GetProperty("hidden").GetBoolean());
            Assert.Null(app.Element("status.item-count"));
            Assert.True(await app.CommandAsync("view.toggle-status-bar"));
            await app.WaitUntilAsync("back, with everything", e => e.Text("status.item-count") == "7 items"
                && e.Text("status.volume") == "Data (D) · 182 GB free");
        }, userData: userData.Path, env: Env(drives));
    }

    /// <summary>100,000 selected items (<c>SE_BENCH_FILES</c> overrides): the sizes are added up off the UI thread.</summary>
    [Fact]
    public async Task SelectingAHundredThousandItemsDoesNotStall()
    {
        var count = int.TryParse(Environment.GetEnvironmentVariable("SE_BENCH_FILES"), out var n) ? n : 100_000;
        using var fixture = Fixture.Make(prefix: "se-bench");
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = 8 },
            i => File.WriteAllBytes(fixture.At($"file{i + 1:000000}.dat"), new byte[10]));

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            async Task<AppState> Wait(string what, Func<AppState, bool> condition)
            {
                var clock = System.Diagnostics.Stopwatch.StartNew();
                while (true)
                {
                    var state = await app.StateAsync(light: true);
                    if (condition(state)) return state;
                    Assert.True(clock.Elapsed < TimeSpan.FromSeconds(120), what + app.LogTail());
                    await Task.Delay(200);
                }
            }
            static string Digits(string text) => new(text.Where(char.IsDigit).ToArray());

            await Wait("the files", s => s.Pane.VisibleCount == count && Digits(Text(s, "count")) == count.ToString(CultureInfo.InvariantCulture));
            await Task.Delay(1500);
            var seen = app.LogLines().Count;
            Assert.True(await app.CommandAsync("edit.select-all"));
            var total = (count * 10 / 1024).ToString(CultureInfo.InvariantCulture);
            var done = await Wait("the sum", s => Text(s, "selection").Contains('('));
            await Task.Delay(1500);
            Assert.StartsWith(count.ToString(CultureInfo.InvariantCulture), Digits(Text(done, "selection")));
            Assert.Contains(total, Digits(Text(done, "selection")));
            Assert.True(Bar(done).GetProperty("backgroundSums").GetInt32() >= 1);

            var stalls = app.LogLines().Skip(seen).Where(l => l.StartsWith("stall ", StringComparison.Ordinal))
                .Select(l => int.Parse(l[6..], CultureInfo.InvariantCulture)).DefaultIfEmpty(0).Max();
            var own = Bar(done).GetProperty("longestUpdateMs").GetDouble();
            output.WriteLine($"\"{Text(done, "selection")}\": longest UI stall {stalls} ms, the status bar's own longest step {own:0} ms");
            Assert.True(own < 100, $"the status bar held the UI thread {own:0} ms");
            Assert.True(stalls < 700, $"select all stalled {stalls} ms");

            // a new selection drops the old sum at once
            await app.SelectAsync("entry:" + fixture.At("file000001.dat"));
            await Wait("one", s => Text(s, "selection") == "1 selected (10 bytes)");
        });
    }
}
