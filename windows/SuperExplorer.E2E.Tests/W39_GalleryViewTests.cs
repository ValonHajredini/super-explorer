using System.Diagnostics;
using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_39 · The gallery view. Steps go through the app's test seam (<c>gallery.test</c>) and real keys posted into the app; the state is
/// <c>features.gallery</c>.
/// </summary>
public class W39_GalleryViewTests(ITestOutputHelper output)
{
    private static async Task<JsonElement> Gallery(SuperExplorerApp app, string what, Func<JsonElement, bool> condition, int seconds = 30)
    {
        var clock = Stopwatch.StartNew();
        JsonElement last = default;
        while (clock.Elapsed < TimeSpan.FromSeconds(seconds))
        {
            var state = await app.StateAsync(light: true);
            last = state.Feature("gallery");
            if (last.ValueKind == JsonValueKind.Object && last.TryGetProperty("shown", out var shown) && shown.GetBoolean() && condition(last)) return last;
            await Task.Delay(100);
        }
        throw new E2EException($"Timed out waiting for: {what}. {last}{app.LogTail()}");
    }

    private static string OnShow(JsonElement g) => Path.GetFileName(g.GetProperty("preview").GetProperty("path").GetString() ?? "");

    private static int Stat(JsonElement g, string name) => g.GetProperty("loader").GetProperty(name).GetInt32();

    [Fact]
    public async Task TheItemOnShowIsInTheMiddleAndTheKeysStepThrough()
    {
        using var fixture = Fixture.Make();
        for (var i = 1; i <= 40; i++) fixture.Write($"p{i:00}.png", Png(640, 400, i));
        fixture.Write("notes.txt", "hello");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("view.as-gallery"));
            var g = await Gallery(app, "the first picture on show", g => OnShow(g) == "notes.txt" || OnShow(g) == "p01.png");
            var first = OnShow(g);
            g = await Gallery(app, "its picture drawn", g => g.GetProperty("preview").GetProperty("content").GetString() is "picture" or "icon" or "shell");
            g = await Gallery(app, "the strip centred", g => g.TryGetProperty("centerError", out var e) && e.ValueKind == JsonValueKind.Number && Math.Abs(e.GetDouble()) <= 2);
            Assert.Contains(" · ", g.GetProperty("caption").GetProperty("detail").GetString());
            Assert.Equal(first, g.GetProperty("caption").GetProperty("name").GetString());

            var menu = await app.MenuAsync(["View", "Gallery"], perform: false);
            Assert.True(menu.Checked);
            Assert.Equal("Ctrl+Shift+8", menu.Key, ignoreCase: true);

            var send = app.TextSetter("gallery.test");
            send("step end");
            g = await Gallery(app, "the last item on show", g => OnShow(g) == "p40.png");
            g = await Gallery(app, "centred on it", g => g.GetProperty("centerError").ValueKind == JsonValueKind.Number && Math.Abs(g.GetProperty("centerError").GetDouble()) <= 2);
            Assert.Equal(1, g.GetProperty("selection").GetInt32());
            send("step left 3");
            g = await Gallery(app, "three back", g => OnShow(g) == "p37.png");
            // the picture is drawn at the size it has room for: its own proportions, never past one point per pixel
            g = await Gallery(app, "the picture of p37", g => g.GetProperty("preview").GetProperty("content").GetString() == "picture" && OnShow(g) == "p37.png");
            var preview = g.GetProperty("preview");
            Assert.InRange(preview.GetProperty("frameWidth").GetDouble() / preview.GetProperty("frameHeight").GetDouble(), 1.59, 1.61);
            Assert.True(preview.GetProperty("pixelWidth").GetInt32() <= 3072);
            // the neighbours are made while it is looked at
            await Gallery(app, "the neighbours prefetched", g => g.GetProperty("prefetched").GetInt32() >= 2);

            app.PostKey("right");
            await Gallery(app, "a real Right key steps", g => OnShow(g) == "p38.png");
            app.PostKey("down");
            await Task.Delay(300);
            g = await Gallery(app, "Down leaves the item", g => true);
            Assert.Equal("p38.png", OnShow(g));
            app.Screenshot("w_39-gallery");
        });
    }

    [Fact]
    public async Task SteppingFastCancelsTheLoadsOfTheItemsPassed()
    {
        using var fixture = Fixture.Make();
        for (var i = 1; i <= 60; i++) fixture.Write($"p{i:00}.png", Png(640, 400, i));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("view.as-gallery"));
            await Gallery(app, "the first picture", g => OnShow(g) == "p01.png" && g.GetProperty("preview").GetProperty("content").GetString() != "none");
            var before = await Gallery(app, "settled", g => g.GetProperty("loader").GetProperty("inFlight").GetInt32() == 0);
            var requests = Stat(before, "requests");
            var cancelled = Stat(before, "cancelled");
            var decoded = Stat(before, "decoded");
            app.TextSetter("gallery.test")("step right 25");
            var after = await Gallery(app, "the last step on show", g => OnShow(g) == "p26.png");
            after = await Gallery(app, "loads over", g => g.GetProperty("loader").GetProperty("inFlight").GetInt32() == 0 && g.GetProperty("loader").GetProperty("waiting").GetInt32() == 0);
            output.WriteLine($"25 steps: {Stat(after, "requests") - requests} requests, {Stat(after, "cancelled") - cancelled} cancelled, {Stat(after, "decoded") - decoded} decoded");
            Assert.True(Stat(after, "cancelled") - cancelled >= 20, "the loads of the items stepped past are cancelled");
            Assert.True(Stat(after, "decoded") - decoded <= 8, "only the item reached (and its neighbours) are decoded");
        }, env: new Dictionary<string, string> { ["SE_GALLERY_DELAY_MS"] = "400" });
    }

    [Fact]
    public async Task TheNameAndTheKindAndSizeAreUnderThePictureAndRenameWorksOnTheCaption()
    {
        using var fixture = Fixture.Make();
        fixture.Write("a.png", Png(300, 200, 1));
        fixture.Write("b.txt", new string('x', 2048));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("view.as-gallery"));
            var g = await Gallery(app, "a.png on show", g => OnShow(g) == "a.png");
            Assert.Equal("a.png", g.GetProperty("caption").GetProperty("name").GetString());
            var detail = g.GetProperty("caption").GetProperty("detail").GetString()!;
            Assert.Contains(" · ", detail);
            Assert.EndsWith("KB", detail);

            app.TextSetter("gallery.test")("step right");
            g = await Gallery(app, "b.txt on show", g => OnShow(g) == "b.txt");
            Assert.Contains("2 KB", g.GetProperty("caption").GetProperty("detail").GetString());

            Assert.True(await app.CommandAsync("file.rename"));
            await app.WaitForElementAsync("rename.box");
            app.SetText("rename.box", "c.txt");
            app.PostKey("enter");
            await Gallery(app, "renamed", g => OnShow(g) == "c.txt" && g.GetProperty("caption").GetProperty("name").GetString() == "c.txt");
            Assert.True(File.Exists(fixture.At("c.txt")));
        });
    }

    [Fact]
    public async Task FiveThousandPicturesScrollInTheStrip()
    {
        const int count = 5_000;
        using var fixture = Fixture.Make(prefix: "se-bench");
        Parallel.For(0, count, new ParallelOptions { MaxDegreeOfParallelism = 8 },
            i => File.WriteAllBytes(fixture.At($"picture{i + 1:0000}.png"), Png(640, 400, i)));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var seen = 0;
            async Task<string> Line(string start, int seconds = 180)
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
            int Number(string line, string before) =>
                int.Parse(Regex.Match(line, Regex.Escape(before) + @"(\d+)").Groups[1].Value, CultureInfo.InvariantCulture);

            Assert.True(await app.CommandAsync("view.as-gallery"));
            var first = await Gallery(app, "the first screen", g => g.GetProperty("tilesWithThumbnail").GetInt32() > 0 && g.GetProperty("entries").GetInt32() == count, 90);
            output.WriteLine($"first screen: {first.GetProperty("visibleTiles").GetInt32()} tiles, working set {first.GetProperty("workingSetMB").GetInt64()} MB");
            await Task.Delay(1500);
            seen = app.LogLines().Count;
            var send = app.TextSetter("gallery.test");
            send("bench-scroll");
            await Line("bench done");
            var steady = app.LogLines().Last(l => l.StartsWith("bench steady", StringComparison.Ordinal));
            var jumps = app.LogLines().Last(l => l.StartsWith("bench jumps", StringComparison.Ordinal));
            output.WriteLine(steady);
            output.WriteLine(jumps);
            var stalls = app.LogLines().Skip(seen).Where(l => l.StartsWith("stall ", StringComparison.Ordinal))
                .Select(l => int.Parse(l[6..], CultureInfo.InvariantCulture)).DefaultIfEmpty(0).Max();
            output.WriteLine($"longest UI stall {stalls} ms");
            Assert.InRange(Number(steady, "p50="), 0, 40);
            Assert.InRange(Number(steady, "max="), 0, 400);
            Assert.True(Number(steady, "over50=") * 100 <= Number(steady, "frames=") * 3 + 3, "under 3 % of frames over 50 ms");
            Assert.InRange(Number(steady, "workingSetMB="), 0, 1_500);
            Assert.InRange(stalls, 0, 700);
            await Gallery(app, "still alive", g => true);
        }, env: new Dictionary<string, string> { ["SE_GALLERY_BENCH_SPEED"] = "20000" });
    }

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
}
