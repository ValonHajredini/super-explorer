using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_27 · Folder sizes. Walks are held at a gate to look at "Calculating…" and to count how many run at once; the answers show in the
/// Size column, the sort, the status bar and the disk card; a change on disk is followed. Fixtures and stand-in drives only.
/// </summary>
public class W27_FolderSizesTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(60);
    private const long Gb = 1L << 30;

    private static Fixture Folders() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Big/one.bin"] = Fixture.Bytes(2000), ["Big/Deep/two.bin"] = Fixture.Bytes(1000),
        ["Mid/m.bin"] = Fixture.Bytes(1000),
        ["Small/s.bin"] = Fixture.Bytes(10),
        ["Tiny/t.bin"] = Fixture.Bytes(5),
        ["Void"] = Fixture.Dir,
        ["a.txt"] = "abc",
    });

    private static JsonElement Sizes(AppState state) => state.Feature("folder-size");
    private static JsonElement Store(AppState state) => Sizes(state).GetProperty("store");

    private static long? Bytes(AppState state, string path)
    {
        var results = Store(state).GetProperty("results");
        return results.TryGetProperty(path, out var one) ? one.GetProperty("bytes").GetInt64() : null;
    }

    private static string? Cell(AppState state, string path) =>
        Sizes(state).GetProperty("cells").EnumerateArray().Where(c => c.GetProperty("path").GetString() == path)
            .Select(c => c.GetProperty("text").GetString()).FirstOrDefault();

    private static List<string> Running(AppState state) =>
        Store(state).GetProperty("running").EnumerateArray().Select(p => p.GetString()!).ToList();

    private static async Task ShowSizesAsync(SuperExplorerApp app)
    {
        Assert.True(await app.CommandAsync("view.show-folder-sizes"));
        await app.WaitUntilStateAsync("the setting is on", s => Store(s).GetProperty("showInList").GetBoolean(), Long);
    }

    [Fact]
    public async Task TheSizeColumnSaysCalculatingThenTheSizeAndAtMostThreeWalksRun()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Big"));
            // off by default: a folder's cell stays empty
            var state = await app.StateAsync();
            Assert.False(Store(state).GetProperty("showInList").GetBoolean());
            Assert.Null(Bytes(state, fixture.At("Big"))); // (the folder you are in is measured: the disk card names it)

            await app.SendAsync("folder-size.test.hold-walks");
            await ShowSizesAsync(app);
            state = await app.WaitUntilStateAsync("every folder is Calculating…, three walks wait at the gate", s =>
                Cell(s, fixture.At("Big")) == "Calculating…" && Store(s).GetProperty("walks").GetProperty("waitingAtGate").GetInt32() == 3, Long);
            var walks = Store(state).GetProperty("walks");
            Assert.True(walks.GetProperty("peak").GetInt32() <= 3);
            Assert.Equal(3, Running(state).Count);
            Assert.Equal("Calculating…", Cell(state, fixture.At("Void")));
            app.Screenshot("w_27-folder-sizes-calculating");

            await app.SendAsync("folder-size.test.release-walks");
            state = await app.WaitUntilStateAsync("every folder has its size", s => new[] { "Big", "Mid", "Small", "Tiny", "Void" }
                .All(n => Bytes(s, fixture.At(n)) != null) && Running(s).Count == 0, Long);
            Assert.Equal(3000, Bytes(state, fixture.At("Big")));
            Assert.Equal(1000, Bytes(state, fixture.At("Mid")));
            Assert.Equal(10, Bytes(state, fixture.At("Small")));
            Assert.Equal(0, Bytes(state, fixture.At("Void")));
            Assert.True(Store(state).GetProperty("walks").GetProperty("peakInFlight").GetInt32() <= 3);
            Assert.NotEqual("Calculating…", Cell(state, fixture.At("Big")));
            Assert.NotEqual(Cell(state, fixture.At("Big")), Cell(state, fixture.At("Mid")));
            app.Screenshot("w_27-folder-sizes");

            // off again: the cells are empty
            Assert.True(await app.CommandAsync("view.show-folder-sizes"));
            await app.WaitUntilStateAsync("off", s => !Store(s).GetProperty("showInList").GetBoolean() && Cell(s, fixture.At("Big")) == null, Long);
        });
    }

    [Fact]
    public async Task SortingBySizeUsesTheRealSizesAndUnmeasuredFoldersComeLast()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Big"));
            await app.SendAsync("folder-size.test.hold-walks");
            await ShowSizesAsync(app);
            Assert.True(await app.CommandAsync("list.sort.size"));
            Assert.True(await app.CommandAsync("list.sort.ascending"));
            await app.WaitUntilStateAsync("sorted by size", s => s.Pane.SortKey.Contains("ize", StringComparison.OrdinalIgnoreCase) && s.Pane.SortAscending, Long);
            // nothing measured: the folders keep their name order
            var state = await app.WaitUntilStateAsync("the walks are waiting", s => Store(s).GetProperty("walks").GetProperty("waitingAtGate").GetInt32() == 3, Long);
            Assert.Equal(["Big", "Mid", "Small", "Tiny", "Void"], state.Pane.VisibleNames!.Where(n => n != "a.txt").ToList());

            await app.SendAsync("folder-size.test.release-walks");
            state = await app.WaitUntilStateAsync("measured and re-sorted", s => Bytes(s, fixture.At("Tiny")) != null
                && s.Pane.VisibleNames!.Where(n => n != "a.txt").SequenceEqual(["Void", "Tiny", "Small", "Mid", "Big"]), Long);

            Assert.True(await app.CommandAsync("list.sort.descending"));
            await app.WaitUntilStateAsync("biggest first", s => !s.Pane.SortAscending
                && s.Pane.VisibleNames!.Where(n => n != "a.txt").SequenceEqual(["Big", "Mid", "Small", "Tiny", "Void"]), Long);
        });
    }

    [Fact]
    public async Task WalksOfFoldersNoLongerWantedAreCancelled()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Big"));
            await app.SendAsync("folder-size.test.hold-walks");
            await app.SelectAsync("entry:" + fixture.At("Big"));
            var state = await app.WaitUntilStateAsync("its walk waits at the gate", s => Running(s).Contains(fixture.At("Big")), Long);

            // the selection moves on: nobody wants Big any more
            await app.SelectAsync("entry:" + fixture.At("a.txt"));
            state = await app.WaitUntilStateAsync("the walk was cancelled", s => !Running(s).Contains(fixture.At("Big"))
                && Store(s).GetProperty("walks").GetProperty("cancelled").GetInt32() == 1, Long);
            Assert.Null(Bytes(state, fixture.At("Big")));
            await app.SendAsync("folder-size.test.release-walks");
        });
    }

    [Fact]
    public async Task TheStatusBarAddsTheSelectedFolderSize()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Big"));
            await app.SelectAsync("entry:" + fixture.At("Void"));
            // nothing is cut short: an empty folder is 0 bytes once measured, "—" before
            await app.WaitUntilAsync("the folder is measured", e => e.Text("status.selection")?.StartsWith("1 selected (", StringComparison.Ordinal) == true
                && e.Text("status.selection") != "1 selected (—)");
            await app.SelectAsync("entry:" + fixture.At("Big"));
            await app.WaitUntilAsync("3 KB", e => e.Text("status.selection")?.Contains("KB", StringComparison.Ordinal) == true);
            app.AddToSelection("entry:" + fixture.At("a.txt"));
            await app.WaitUntilAsync("a file and a folder add up", e => e.Text("status.selection")?.StartsWith("2 selected (", StringComparison.Ordinal) == true
                && e.Text("status.selection")!.Contains("KB", StringComparison.Ordinal));
        });
    }

    [Fact]
    public async Task ADriveRootIsMeasuredOnlyOnRequestAndTheDiskCardShowsTheSlice()
    {
        using var drives = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Data (D)/.capacity"] = "100000 200000",
            ["Data (D)/Projects/Alpha/a.bin"] = Fixture.Bytes(40_000),
            ["Data (D)/Projects/b.bin"] = Fixture.Bytes(2_000),
            ["Data (D)/Loose.bin"] = Fixture.Bytes(500),
        });
        var root = drives.At("Data (D)");
        var projects = drives.At("Data (D)/Projects");
        var env = new Dictionary<string, string> { ["SE_VOLUMES_DIR"] = drives.Path };
        await SuperExplorerApp.WithAppAsync(root, async app =>
        {
            await app.WaitForElementAsync("entry:" + projects);
            // the root is the drive: "This folder", no size, a button — and nothing walks
            var state = await app.WaitUntilStateAsync("the card is about the drive's root",
                s => Sizes(s).GetProperty("diskCard").ValueKind == JsonValueKind.Object && Sizes(s).GetProperty("diskCard").GetProperty("shown").GetBoolean()
                     && Sizes(s).GetProperty("diskCard").GetProperty("calculate").GetBoolean(), Long);
            var card = Sizes(state).GetProperty("diskCard");
            Assert.Equal("This folder", card.GetProperty("kicker").GetString());
            Assert.Equal("—", card.GetProperty("size").GetString());
            Assert.Equal(0, Store(state).GetProperty("walks").GetProperty("started").GetInt32());

            // a selected folder: its size and its slice of the bar
            await app.SelectAsync("entry:" + projects);
            state = await app.WaitUntilStateAsync("Projects is measured", s => Bytes(s, projects) == 42_000, Long);
            try { await app.WaitUntilStateAsync("the card shows it", s =>
            {
                var c = Sizes(s).GetProperty("diskCard");
                return c.GetProperty("kicker").GetString() == "Selected folder" && c.GetProperty("name").GetString() == "Projects"
                       && c.GetProperty("legend").GetString()!.Contains("Projects", StringComparison.Ordinal);
            }, Long); }
            catch (E2EException) { throw new Exception("CARD " + Sizes(await app.StateAsync()).GetProperty("diskCard")); }
            state = await app.StateAsync();
            card = Sizes(state).GetProperty("diskCard");
            Assert.NotEqual("—", card.GetProperty("size").GetString());
            Assert.True(card.GetProperty("slicePercent").GetDouble() > 0);
            Assert.NotNull((await app.WaitUntilAsync("the card's bar", e => e.WithId("folder-size.card.bar") != null)).WithId("folder-size.card.bar"));
            app.Screenshot("w_27-disk-card-folder");

            // Calculate on the root: now it is measured (and only now)
            await app.SelectAsync("entry:" + drives.At("Data (D)/Loose.bin"));
            await app.WaitUntilStateAsync("the root again", s => Sizes(s).GetProperty("diskCard").GetProperty("calculate").GetBoolean(), Long);
            await app.InvokeAsync("folder-size.card.calculate");
            await app.WaitUntilStateAsync("the root is measured", s => Bytes(s, root) >= 42_500
                && !Sizes(s).GetProperty("diskCard").GetProperty("calculate").GetBoolean(), Long);
        }, env: env);
    }

    [Fact]
    public async Task ASizeFollowsChangesOnDisk()
    {
        using var fixture = Folders();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Big"));
            await ShowSizesAsync(app);
            var big = fixture.At("Big");
            var state = await app.WaitUntilStateAsync("measured", s => Bytes(s, big) == 3000
                && Store(s).GetProperty("watch").GetProperty("roots").GetArrayLength() > 0, Long);

            // a brand-new watch is blind for a moment: write until the size moves
            var deadline = DateTime.UtcNow + Long;
            var n = 0;
            while (Bytes(state, big) != 4000 && DateTime.UtcNow < deadline)
            {
                if (n++ == 0 || n % 10 == 0) fixture.Write("Big/Deep/more.bin", new byte[1000]);
                await Task.Delay(300);
                state = await app.StateAsync();
            }
            Assert.Equal(4000, Bytes(state, big));
            Assert.True(Store(state).GetProperty("watch").GetProperty("batches").GetInt32() >= 1
                        || Store(state).GetProperty("walks").GetProperty("finished").GetInt32() > 5);
        });
    }
}
