using System.Diagnostics;
using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using SuperExplorer.E2EKit;
using Windows.Media.Editing;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using Windows.Storage;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_08 · The icon view with real thumbnails. Apart from <see cref="RealKeysAndTheRealMouse"/> nothing here moves the mouse or
/// types: everything goes through UI Automation, commands and the app's test seam (<c>icons.test</c>).
/// </summary>
public class W08_IconViewTests(ITestOutputHelper output)
{
    private const string LongName = "a very long picture name that cannot possibly fit on the two lines under an icon, not even half of it.png";

    private sealed record Tile(
        int Index, string Name, string Label, string Info, bool HasThumbnail, bool HasPicture, int PictureWidth, int PictureHeight,
        int LabelLines, double X, double Y, double Width, double Height);

    private sealed record Stats(int Requests, int CacheHits, int Generated, int NoThumbnail, int Cancelled, int PeakInFlight, int Waiting, long CacheBytes);

    private sealed record Icons(
        bool Shown, double IconSize, int Columns, int Entries, string Selected, double ScrollY, long WorkingSetMB, Stats Thumbnails,
        List<Tile> Tiles);

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    private static async Task<Icons> State(SuperExplorerApp app) =>
        (await app.StateAsync(light: true)).Feature("icon-view").Deserialize<Icons>(Json)!;

    private static async Task<Icons> Until(SuperExplorerApp app, string what, Func<Icons, bool> condition, int seconds = 20)
    {
        var clock = Stopwatch.StartNew();
        while (true)
        {
            var state = await State(app);
            if (state.Shown && condition(state)) return state;
            if (clock.Elapsed > TimeSpan.FromSeconds(seconds))
                throw new E2EException($"Timed out waiting for: {what}. {JsonSerializer.Serialize(state)}{app.LogTail()}");
            await Task.Delay(100);
        }
    }

    private static Task<AppState> ShowsView(SuperExplorerApp app, string folder, string mode) =>
        app.WaitUntilStateAsync($"{folder} shown as {mode}", s =>
            s.Pane.Path.EndsWith(folder, StringComparison.OrdinalIgnoreCase) && s.Pane.ViewMode == mode && s.Pane.LoadState == "loaded");

    [Fact]
    public async Task TheViewIsSwitchedAndRememberedPerFolder()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Docs/notes.txt"] = "x", ["Pictures/a.png"] = "x" });
        using var userData = Fixture.Make(prefix: "se-userdata");
        var name = Path.GetFileName(fixture.Path);
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await ShowsView(app, name, "list");
            await app.InvokeAsync("toolbar.view.as-icons");
            await ShowsView(app, name, "icon");
            await app.WaitForElementAsync("icon-grid");
            var els = await app.WaitUntilAsync("the folders as tiles", e => e.EntryNames().SequenceEqual(["Docs", "Pictures"]));
            Assert.True(els.WithId("toolbar.view.as-icons")!.IsToggledOn);
            Assert.False(els.WithId("toolbar.view.as-list")!.IsToggledOn);
            var menu = await app.MenuAsync(["View", "Icons"], perform: false);
            Assert.True(menu.Checked);
            Assert.Equal("Ctrl+Shift+2", menu.Key, ignoreCase: true);

            // a folder nobody chose a view for keeps the pane's; choose Details there
            await app.InvokeAsync("entry:" + fixture.At("Docs"));
            await ShowsView(app, "Docs", "icon");
            Assert.True(await app.CommandAsync("view.as-list"));
            await ShowsView(app, "Docs", "list");
            await app.WaitForElementAsync("list");
            Assert.True(await app.CommandAsync("go.back"));
            await ShowsView(app, name, "icon");
            await app.WaitForElementAsync("icon-grid");
            Assert.True(await app.CommandAsync("go.forward"));
            await ShowsView(app, "Docs", "list");
            await app.WaitForElementAsync("list");
        }, userData: userData.Path);

        // without this the last session (the tab left in Docs) would come back instead of the start folder
        File.Delete(userData.At("settings/session.json"));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await ShowsView(app, name, "icon");
            await app.WaitForElementAsync("icon-grid");
            await app.InvokeAsync("entry:" + fixture.At("Docs"));
            await ShowsView(app, "Docs", "list");
        }, userData: userData.Path);
    }

    [Fact]
    public async Task ThumbnailsNamesAndTheLineUnderThem()
    {
        using var fixture = Fixture.Make();
        fixture.Write("wide picture.png", Png(640, 320, 1));
        fixture.Write(LongName, Png(300, 300, 2));
        fixture.Write("page.pdf", Pdf());
        fixture.Write("data.se-nothing", new byte[2048]);
        for (var i = 0; i < 13; i++) fixture.Write($"Folder/f{i}.txt", "x");
        fixture.Hide("Folder/f0.txt");
        await MakeVideoAsync(fixture.Path, "clip.mp4");

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("view.as-icons"));
            var state = await Until(app, "every picture", s => s.Tiles.Count == 6 && s.Tiles.All(t => t.HasPicture)
                && s.Tiles.Count(t => t.HasThumbnail) >= 4 && s.Tiles.Single(t => t.Name == "Folder").Info != "");
            Tile Of(string name) => state.Tiles.Single(t => t.Name == name);
            foreach (var name in new[] { "wide picture.png", LongName, "page.pdf", "clip.mp4" }) Assert.True(Of(name).HasThumbnail, name);
            Assert.False(Of("data.se-nothing").HasThumbnail);
            Assert.False(Of("Folder").HasThumbnail);
            var wide = Of("wide picture.png");
            Assert.Equal(2 * wide.PictureHeight, wide.PictureWidth);
            Assert.True(Of("page.pdf").PictureHeight > Of("page.pdf").PictureWidth);

            Assert.Equal("12 items", Of("Folder").Info);
            Assert.Equal("2 KB", Of("data.se-nothing").Info);
            Assert.Equal(2, Of(LongName).LabelLines);
            Assert.Contains("…", Of(LongName).Label);
            Assert.StartsWith("a very long", Of(LongName).Label);
            Assert.EndsWith(".png", Of(LongName).Label);
            Assert.Equal(1, Of("page.pdf").LabelLines);
            Assert.Equal("page.pdf", Of("page.pdf").Label);
            // the whole name stays the tile's name for Narrator, the line under it its help text
            var els = app.Elements();
            Assert.Equal(LongName, els.Text("entry:" + fixture.At(LongName)));
            Assert.Equal("12 items", app.HelpText("entry:" + fixture.At("Folder")));
            app.Screenshot("w_08-icon-view");
        });
    }

    [Fact]
    public async Task TheSliderSizesTheIconsAndTheSizeIsRemembered()
    {
        using var fixture = Fixture.Make();
        for (var i = 0; i < 30; i++) fixture.Write($"p{i:00}.png", Png(200, 120, i));
        using var userData = Fixture.Make(prefix: "se-userdata");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.Null(app.Element("status.icon-size")); // only while icons are shown
            Assert.True(await app.CommandAsync("view.as-icons"));
            await app.WaitForElementAsync("status.icon-size");
            Assert.Equal(64, app.Range("status.icon-size"));
            var before = await Until(app, "thumbnails", s => s.Tiles.Count > 0 && s.Tiles.All(t => t.HasThumbnail));
            Assert.Equal(96, before.Tiles[0].Width);

            app.SetRange("status.icon-size", 256);
            var big = await Until(app, "big tiles", s => s.IconSize == 256 && s.Tiles.All(t => t.HasThumbnail && t.PictureWidth >= 200));
            Assert.Equal(288, big.Tiles[0].Width);
            Assert.True(big.Columns < before.Columns);
            Assert.Equal(big.Columns, big.Tiles.Count(t => t.Y == big.Tiles[0].Y)); // what the app computes is what is laid out

            app.SetRange("status.icon-size", 32);
            var small = await Until(app, "small tiles", s => s.IconSize == 32 && s.Tiles.All(t => t.HasThumbnail && t.PictureWidth <= 64));
            Assert.Equal(88, small.Tiles[0].Width);
            Assert.True((await app.MenuAsync(["View", "Smaller icons"], perform: false)).Enabled);
            Assert.True(await app.CommandAsync("view.icons-bigger"));
            await Until(app, "one step bigger", s => s.IconSize == 48);
            await Task.Delay(600); // the size is written a quarter of a second after the last change
        }, userData: userData.Path);
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Until(app, "the remembered view and size", s => s.IconSize == 48 && s.Entries == 30);
        }, userData: userData.Path);
    }

    [Fact]
    public async Task TheRectangleArrowsAndShiftSelect()
    {
        using var fixture = Fixture.Make();
        for (var i = 0; i < 20; i++) fixture.Write($"f{i:00}.txt", "x");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("view.as-icons"));
            var state = await Until(app, "tiles", s => s.Tiles.Count == 20);
            var columns = state.Columns;
            Assert.InRange(columns, 3, 12);
            var box = app.TextSetter("icons.test");
            // one step at a time: the app must have taken one before the box gets the next
            async Task Send(string step)
            {
                var taken = app.LogLines().Count(l => l.StartsWith("test ", StringComparison.Ordinal));
                box(step);
                var clock = Stopwatch.StartNew();
                while (app.LogLines().Count(l => l.StartsWith("test ", StringComparison.Ordinal)) == taken)
                {
                    if (clock.Elapsed > TimeSpan.FromSeconds(5)) throw new E2EException($"\"{step}\" was not taken.{app.LogTail()}");
                    await Task.Delay(20);
                }
            }
            async Task Do(string step, string expected)
            {
                await Send(step);
                await Until(app, $"{step} -> {expected}", s => s.Selected == expected);
            }
            var cell = (state.Tiles[0].Width, state.Tiles[0].Height);
            // points inside the grid: from the margin left of the first tile, across the icons of the first three tiles
            double left = state.Tiles[0].X, top = state.Tiles[0].Y;
            string P(double x, double y) => string.Create(CultureInfo.InvariantCulture, $"{left + x} {top + y}");

            await Send($"press {P(1, 30)} empty tile replace");
            await Do($"move {P(2.5 * cell.Width, 40)}", "0-2");
            await Do($"move {P(2.5 * cell.Width, cell.Height + 40)}", $"0-2,{columns}-{columns + 2}");
            await Send("release");
            await app.WaitUntilStateAsync("six selected", s => s.Pane.SelectionCount == 6);

            // Ctrl toggles what it touches, Esc takes it back
            await Send($"press {P(1, 30)} empty tile toggle");
            await Do($"move {P(cell.Width / 2, 30)}", $"1-2,{columns}-{columns + 2}");
            await Do("cancel", $"0-2,{columns}-{columns + 2}");

            // a drag that starts on the file draws nothing
            await Send($"press {P(cell.Width / 2, 30)} file tile replace");
            await Do($"move {P(4 * cell.Width, 200)}", $"0-2,{columns}-{columns + 2}");
            await Send("release");

            await Do($"press {P(1, 30)} empty tile replace", $"0-2,{columns}-{columns + 2}");
            await Do($"move {P(cell.Width / 2, 31)}", "0");
            await Send("release");
            await Do("arrow right", "1");
            await Do("arrow down", $"{1 + columns}");
            await Do("arrow up", "1");
            await Do("arrow left", "0");
            await Do("arrow right shift", "0-1");
            await Do("arrow down shift", $"0-{1 + columns}");
            await Do("arrow left shift", $"0-{columns}");
            await Do("arrow end", "19");
            await Do("arrow home shift", "0-19");
            await Do("select-none", "");
            await Do("select-all", "0-19");
        });
    }

    [Fact]
    public async Task RealKeysAndTheRealMouse()
    {
        using var fixture = Fixture.Make();
        for (var i = 0; i < 20; i++) fixture.Write($"f{i:00}.txt", "x");
        string Entry(int i) => "entry:" + fixture.At($"f{i:00}.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("ctrl+shift+2");
                var state = await Until(app, "the shortcut shows icons", s => s.Tiles.Count == 20);
                var columns = state.Columns;
                await app.ClickAsync(Entry(0));
                await Until(app, "the first", s => s.Selected == "0");
                await app.KeyAsync("right");
                await Until(app, "right", s => s.Selected == "1");
                await app.KeyAsync("down");
                await Until(app, "down a row", s => s.Selected == $"{1 + columns}");
                await app.KeyAsync("shift+right");
                await Until(app, "shift+right", s => s.Selected == $"{1 + columns}-{2 + columns}");
                await app.ClickAsync(Entry(4), modifiers: "shift");
                await Until(app, "shift+click from the anchor", s => s.Selected == $"4-{1 + columns}" || s.Selected == $"{1 + columns}-4");

                // the rectangle, from the margin beside the first tile across the second
                var first = app.Element(Entry(0))!.Bounds;
                var second = app.Element(Entry(1))!.Bounds;
                await app.DragAsync(first.Left + 3, first.Top + 20, second.Left + second.Width / 2, second.Top + 30);
                await Until(app, "the rectangle", s => s.Selected == "0-1");
            });
        });
    }

    [Fact]
    public async Task RequestsForTilesThatScrolledAwayAreCancelled()
    {
        using var fixture = Fixture.Make();
        for (var i = 0; i < 400; i++) fixture.Write($"p{i:000}.png", Png(64, 64, i));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("view.as-icons"));
            var first = await Until(app, "requests waiting", s => s.Thumbnails.Requests > 8 && s.Thumbnails.Waiting > 0);
            var send = app.TextSetter("icons.test");
            send("arrow end");
            // the tiles now on screen get theirs, though they were asked for last
            var end = await Until(app, "the last tiles' thumbnails", s =>
                s.Tiles.Any(t => t.Index == 399) && s.Tiles.All(t => t.HasThumbnail) && s.Thumbnails.Waiting == 0, 60);
            output.WriteLine($"at first {first.Thumbnails}");
            output.WriteLine($"at the end {end.Thumbnails}");
            Assert.True(end.Thumbnails.Cancelled > 0, "nothing was cancelled");
            Assert.True(end.Thumbnails.Generated < 400, "every file got a thumbnail although most were never seen");
            Assert.InRange(end.Thumbnails.PeakInFlight, 1, 8);
        }, env: new Dictionary<string, string> { ["SE_THUMBNAIL_DELAY_MS"] = "400" });
    }

    [Fact]
    public async Task FiveThousandPicturesScroll()
    {
        const int count = 5_000;
        using var fixture = Fixture.Make(prefix: "se-bench");
        var clock = Stopwatch.StartNew();
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = 8 },
            i => File.WriteAllBytes(fixture.At($"picture{i + 1:0000}.png"), Png(640, 400, i)));
        output.WriteLine($"{count} pictures made in {clock.Elapsed.TotalSeconds:0} s");

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var seen = 0;
            async Task<string> Line(string start, int seconds = 120)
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
            int Mark(string what)
            {
                var lines = app.LogLines();
                var longest = lines.Skip(seen).Where(l => l.StartsWith("stall ", StringComparison.Ordinal))
                    .Select(l => int.Parse(l[6..], CultureInfo.InvariantCulture)).DefaultIfEmpty(0).Max();
                output.WriteLine($"{what}: longest UI stall {(longest == 0 ? "under 50" : longest.ToString(CultureInfo.InvariantCulture))} ms");
                seen = lines.Count;
                return longest;
            }
            int Number(string line, string before) =>
                int.Parse(Regex.Match(line, Regex.Escape(before) + @"(\d+)").Groups[1].Value, CultureInfo.InvariantCulture);

            Mark("opening the folder");
            var opening = Stopwatch.StartNew();
            Assert.True(await app.CommandAsync("view.as-icons"));
            var first = await Until(app, "the first screen's thumbnails", s => s.Tiles.Count > 0 && s.Tiles.All(t => t.HasThumbnail), 60);
            output.WriteLine($"first screen ({first.Tiles.Count} tiles) with thumbnails after {opening.ElapsedMilliseconds} ms, working set {first.WorkingSetMB} MB");
            await Task.Delay(1500);
            Mark("switching to icons");

            var send = app.TextSetter("icons.test");
            await Task.Delay(1000);
            Mark("(the test looking up its controls)");
            send("bench-scroll");
            await Line("bench done");
            var steady = app.LogLines().Last(l => l.StartsWith("bench steady", StringComparison.Ordinal));
            var jumps = app.LogLines().Last(l => l.StartsWith("bench jumps", StringComparison.Ordinal));
            output.WriteLine(steady);
            output.WriteLine(jumps);
            var scrolling = Mark("scrolling");

            send("select-all");
            var all = await Line("test select-all");
            output.WriteLine(all);
            await Task.Delay(1500);
            var selecting = Mark("select all");
            send("select-none");
            var none = await Line("test select-none");
            output.WriteLine(none);
            await Task.Delay(1000);
            var deselecting = Mark("select none");
            send("arrow end");
            await Line("test arrow end");
            await Task.Delay(1000);
            var end = Mark("End");
            var last = await Until(app, "the last screen", s => s.Tiles.Any(t => t.Index == count - 1) && s.Tiles.All(t => t.HasThumbnail), 60);
            output.WriteLine($"after all that: {last.Thumbnails}, working set {last.WorkingSetMB} MB, {last.Tiles.Count} tiles realised");

            Assert.True(Number(steady, "p50=") <= 34, steady);
            Assert.True(Number(steady, "max=") < 500, steady);
            Assert.True(Number(jumps, "max=") < 600, jumps);
            Assert.True(scrolling < 600, $"scrolling stalled {scrolling} ms");
            Assert.True(selecting < 700, $"select all stalled {selecting} ms");
            Assert.True(deselecting < 700, $"select none stalled {deselecting} ms");
            Assert.True(end < 700, $"End stalled {end} ms");
            // bounded: no pictures but those on screen and the cache, which has a limit
            Assert.True(last.Thumbnails.CacheBytes <= 192L * 1024 * 1024, "the cache grew past its limit");
            Assert.True(last.Tiles.Count < 300, $"{last.Tiles.Count} tiles realised");
            Assert.True(last.WorkingSetMB < 700, $"working set {last.WorkingSetMB} MB");
            Assert.True(last.Thumbnails.Cancelled > 0, "nothing that scrolled away was cancelled");
            Assert.InRange(last.Thumbnails.PeakInFlight, 1, 8);
        });
    }

    // MARK: fixtures

    /// <summary>A plain PNG: one colour per seed with a diagonal band, so that pictures look different.</summary>
    private static byte[] Png(int width, int height, int seed)
    {
        static void Chunk(Stream to, string type, byte[] data)
        {
            var bytes = Encoding.ASCII.GetBytes(type).Concat(data).ToArray();
            var crc = 0xFFFFFFFFu;
            foreach (var b in bytes)
            {
                crc ^= b;
                for (var k = 0; k < 8; k++) crc = (crc & 1) != 0 ? 0xEDB88320u ^ (crc >> 1) : crc >> 1;
            }
            Span<byte> word = stackalloc byte[4];
            System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(word, (uint)data.Length);
            to.Write(word);
            to.Write(bytes);
            System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(word, ~crc);
            to.Write(word);
        }

        var raw = new byte[(width * 3 + 1) * height];
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
            {
                var at = y * (width * 3 + 1) + 1 + x * 3;
                var band = Math.Abs(x * height / width - y) < height / 8;
                raw[at] = band ? (byte)255 : (byte)(seed * 53 % 200);
                raw[at + 1] = band ? (byte)255 : (byte)(seed * 97 % 200);
                raw[at + 2] = band ? (byte)255 : (byte)(80 + seed * 29 % 150);
            }
        using var packed = new MemoryStream();
        using (var deflate = new ZLibStream(packed, CompressionLevel.Fastest, leaveOpen: true)) deflate.Write(raw);
        var header = new byte[13];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(header, (uint)width);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(header.AsSpan(4), (uint)height);
        header[8] = 8;
        header[9] = 2;
        using var png = new MemoryStream();
        png.Write([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
        Chunk(png, "IHDR", header);
        Chunk(png, "IDAT", packed.ToArray());
        Chunk(png, "IEND", []);
        return png.ToArray();
    }

    /// <summary>One portrait page with a grey box on it.</summary>
    private static byte[] Pdf()
    {
        var text = new StringBuilder("%PDF-1.4\n");
        var offsets = new List<int>();
        const string drawing = "0.4 g 30 200 140 160 re f";
        string[] objects =
        [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 400] /Contents 4 0 R >>",
            $"<< /Length {drawing.Length} >>\nstream\n{drawing}\nendstream",
        ];
        for (var i = 0; i < objects.Length; i++)
        {
            offsets.Add(text.Length);
            text.Append($"{i + 1} 0 obj\n{objects[i]}\nendobj\n");
        }
        var table = text.Length;
        text.Append($"xref\n0 {objects.Length + 1}\n0000000000 65535 f \n");
        foreach (var offset in offsets) text.Append($"{offset:D10} 00000 n \n");
        text.Append($"trailer\n<< /Size {objects.Length + 1} /Root 1 0 R >>\nstartxref\n{table}\n%%EOF\n");
        return Encoding.ASCII.GetBytes(text.ToString());
    }

    /// <summary>A second of one colour, encoded by Windows itself.</summary>
    private static async Task MakeVideoAsync(string folder, string name)
    {
        var composition = new MediaComposition();
        composition.Clips.Add(MediaClip.CreateFromColor(new Windows.UI.Color { A = 255, R = 30, G = 140, B = 90 }, TimeSpan.FromSeconds(1)));
        var file = await (await StorageFolder.GetFolderFromPathAsync(folder)).CreateFileAsync(name);
        var result = await composition.RenderToFileAsync(file, MediaTrimmingPreference.Fast, MediaEncodingProfile.CreateMp4(VideoEncodingQuality.Vga));
        Assert.Equal(TranscodeFailureReason.None, result);
    }
}
