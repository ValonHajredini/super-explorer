using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_31 · The preview pane: file info, folders and images. Fixture folders only. Alt+P is real input (one test); everything else runs
/// the commands, so no test needs the window in front.
/// </summary>
public class W31_PreviewPaneTests(ITestOutputHelper output)
{
    /// <summary>A w x h picture: the left half red, the right half blue (a 24-bit BMP, which Windows decodes like any other).</summary>
    internal static byte[] Bmp(int width, int height)
    {
        var rowSize = (width * 3 + 3) / 4 * 4;
        var bytes = new byte[54 + rowSize * height];
        bytes[0] = (byte)'B'; bytes[1] = (byte)'M';
        BitConverter.GetBytes(bytes.Length).CopyTo(bytes, 2);
        BitConverter.GetBytes(54).CopyTo(bytes, 10);
        BitConverter.GetBytes(40).CopyTo(bytes, 14);
        BitConverter.GetBytes(width).CopyTo(bytes, 18);
        BitConverter.GetBytes(height).CopyTo(bytes, 22);
        BitConverter.GetBytes((short)1).CopyTo(bytes, 26);
        BitConverter.GetBytes((short)24).CopyTo(bytes, 28);
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
            {
                var at = 54 + y * rowSize + x * 3;
                if (x < width / 2) bytes[at + 2] = 255; else bytes[at] = 255;
            }
        return bytes;
    }

    private static JsonElement Preview(AppState state) => state.Feature("preview");
    private static string? Str(JsonElement e, string name) => e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;
    private static JsonElement Renderer(AppState state) => Preview(state).GetProperty("rendererState");

    private static Fixture Folder()
    {
        var fx = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Alpha/inner.txt"] = "x", ["Alpha/two.txt"] = "y", ["Alpha/three.txt"] = "z",
            ["notes.txt"] = Fixture.Bytes(1024), ["report.bin"] = Fixture.Bytes(2048), ["Beta"] = Fixture.Dir,
        });
        fx.Write("photo.bmp", Bmp(800, 600));
        return fx;
    }

    [Fact]
    public async Task ShowsTheCardsAndKeepsOneWidth()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fx.At("notes.txt"));
            var first = await app.StateAsync();
            Assert.False(Preview(first).GetProperty("shown").GetBoolean());
            Assert.Null(app.Element("preview.pane"));

            // Alt+P, the real key, shows the pane
            await app.ClickAsync("entry:" + fx.At("notes.txt"));
            await app.KeyAsync("alt+p");
            await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
            var state = await app.WaitUntilStateAsync("the card of notes.txt", s => Str(Preview(s), "title") == "notes.txt");
            var width = Preview(state).GetProperty("width").GetDouble();
            Assert.InRange(width, 240, 640);
            Assert.Equal("single", Str(Preview(state), "target"));
            Assert.Contains("1 KB", Str(Preview(state), "subtitle"));
            var labels = Preview(state).GetProperty("rows").EnumerateArray().Select(r => r.GetProperty("label").GetString()).ToList();
            Assert.Equal(["Created", "Modified", "Where"], labels);
            var actions = Preview(state).GetProperty("actions").EnumerateArray().Select(a => a.GetProperty("id").GetString()).ToList();
            Assert.Equal(["preview.open", "preview.open-with", "preview.dropstack", "preview.copy-path", "preview.show-in-explorer", "preview.properties"], actions);
            Assert.NotNull(app.Element("preview.action:preview.open"));
            Assert.NotNull(app.Element("preview.more"));

            // a folder: its item count; several: a count and a total; the width never moves with the selection
            await app.SelectAsync("entry:" + fx.At("Alpha"));
            state = await app.WaitUntilStateAsync("the folder", s => Str(Preview(s), "title") == "Alpha" && (Str(Preview(s), "subtitle") ?? "").Contains("3 items"));
            Assert.Equal(width, Preview(state).GetProperty("width").GetDouble());
            app.AddToSelection("entry:" + fx.At("notes.txt"));
            app.AddToSelection("entry:" + fx.At("report.bin"));
            state = await app.WaitUntilStateAsync("three items", s => Str(Preview(s), "title") == "3 items");
            Assert.Equal("multiple", Str(Preview(state), "target"));
            Assert.Contains("3 KB", Str(Preview(state), "subtitle"));
            Assert.Contains("folder sizes not included", Str(Preview(state), "subtitle"));
            Assert.Equal(width, Preview(state).GetProperty("width").GetDouble());

            // nothing selected: the folder the pane is in
            await app.InvokeAsync("entry:" + fx.At("Beta"));
            state = await app.WaitUntilStateAsync("in Beta", s => s.Pane.Path == fx.At("Beta"));
            state = await app.WaitUntilStateAsync("the folder itself", s => Str(Preview(s), "target") == "folder" && Str(Preview(s), "title") == "Beta");
            Assert.Equal("File folder · 0 items", Str(Preview(state), "subtitle"));
            Assert.Equal(width, Preview(state).GetProperty("width").GetDouble());
            app.Screenshot("w_31-folder-card");
        });
    }

    private static async Task Show(SuperExplorerApp app)
    {
        await app.CommandAsync("preview.toggle");
        await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
    }

    [Fact]
    public async Task ImagesFitZoomAndRotate()
    {
        using var fx = Folder();
        fx.Write("huge.bmp", Bmp(6000, 4000));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await app.SelectAsync("entry:" + fx.At("photo.bmp"));
            var state = await app.WaitUntilStateAsync("the picture is up", s =>
                Str(Preview(s), "renderer") == "preview.image" && Str(Renderer(s), "state") == "ready");
            Assert.Equal("800 × 600 · Fit", Str(Renderer(state), "status"));
            Assert.Equal(800, Renderer(state).GetProperty("naturalWidth").GetInt32());
            Assert.True(Renderer(state).GetProperty("shownWidth").GetDouble() <= Renderer(state).GetProperty("boxWidth").GetDouble());
            Assert.Contains(Preview(state).GetProperty("rows").EnumerateArray(), r => r.GetProperty("label").GetString() == "Dimensions");
            app.Screenshot("w_31-preview-pane");

            await app.CommandAsync("preview.zoom-actual");
            state = await app.WaitUntilStateAsync("100 %", s => Renderer(s).GetProperty("zoomPercent").ValueKind == JsonValueKind.Number);
            Assert.Equal("800 × 600 · 100%", Str(Renderer(state), "status"));
            await app.CommandAsync("preview.zoom-in");
            state = await app.WaitUntilStateAsync("125 %", s => Renderer(s).GetProperty("zoomPercent").GetDouble() == 125);
            await app.CommandAsync("preview.zoom-fit");
            await app.WaitUntilStateAsync("Fit", s => Renderer(s).GetProperty("zoomPercent").ValueKind == JsonValueKind.Null);

            await app.CommandAsync("preview.rotate");
            state = await app.WaitUntilStateAsync("turned", s => Renderer(s).GetProperty("rotation").GetInt32() == 90);
            Assert.Equal(800, Renderer(state).GetProperty("naturalWidth").GetInt32()); // the view turns, never the file

            // a huge picture is decoded small
            await app.SelectAsync("entry:" + fx.At("huge.bmp"));
            state = await app.WaitUntilStateAsync("the huge picture", s =>
                Str(Renderer(s), "state") == "ready" && Renderer(s).GetProperty("naturalWidth").GetInt32() == 6000);
            Assert.True(Renderer(state).GetProperty("bitmapSide").GetInt32() <= 4096);
            Assert.Equal(0, Renderer(state).GetProperty("rotation").GetInt32()); // a new selection starts upright

            // a damaged one says so in words
            fx.Write("broken.bmp", "not a picture");
            await app.SelectAsync("entry:" + fx.At("broken.bmp"));
            state = await app.WaitUntilStateAsync("the message", s => Str(Renderer(s), "state") == "failed");
            Assert.Contains("can’t be shown", Str(Renderer(state), "message"));
        });
    }

    [Fact]
    public async Task ArrowingFastThroughManyPhotosDecodesOnlyWhatIsNeeded()
    {
        using var fx = Fixture.Make();
        var tiny = Bmp(64, 48);
        for (var i = 0; i < 300; i++) File.WriteAllBytes(fx.At($"p{i:D4}.bmp"), tiny);
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await app.SelectAsync("entry:" + fx.At("p0000.bmp"));
            await app.WaitUntilStateAsync("first decoded", s => s.Feature("preview-image").GetProperty("decoded").GetInt32() >= 1);
            var before = (await app.StateAsync()).Feature("preview-image").GetProperty("requests").GetInt32();
            for (var i = 0; i < 40; i++) await app.KeyAsync("down");
            var state = await app.WaitUntilStateAsync("settled on the last one", s =>
                Str(Preview(s), "title") == "p0040.bmp" && Str(Renderer(s), "state") == "ready" && s.Feature("preview-image").GetProperty("inFlight").GetInt32() == 0);
            var stats = state.Feature("preview-image");
            output.WriteLine(stats.ToString());
            Assert.True(stats.GetProperty("peakInFlight").GetInt32() <= 2);
            Assert.Equal(1, stats.GetProperty("liveRenderers").GetInt32());
            Assert.True(stats.GetProperty("requests").GetInt32() - before <= 41);
        }, env: new Dictionary<string, string> { ["SE_PREVIEW_DELAY_MS"] = "150" });
    }

    [Fact]
    public async Task ANarrowWindowPutsThePaneAsideAndBringsItBack()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await app.StateAsync();
            var frame = state.Window.Frame!;
            Task Resize(double width) => app.SendAsync("tabs.e2e-window", new Dictionary<string, object?>
            { ["x"] = frame.X, ["y"] = frame.Y, ["width"] = width, ["height"] = frame.Height });

            await Resize(640);
            state = await app.WaitUntilStateAsync("the pane steps aside", s => !Preview(s).GetProperty("shown").GetBoolean() && !Preview(s).GetProperty("hasRoom").GetBoolean());
            Assert.True(Preview(state).GetProperty("userWants").GetBoolean()); // the wish is kept
            Assert.Null(app.Element("preview.pane"));

            await Resize(frame.Width);
            await app.WaitUntilStateAsync("the pane is back", s => Preview(s).GetProperty("shown").GetBoolean());
        });
    }
}
