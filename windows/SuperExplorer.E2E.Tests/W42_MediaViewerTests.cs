using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// The picture and video viewer (the Mac's X17): Enter on a picture opens it in a window of its own over the folder's pictures and videos, ← → step without
/// wrapping, Home / End jump, Esc closes. Real keys; the selection is made through UI Automation.
/// </summary>
public class W42_MediaViewerTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(30);
    private static JsonElement V(AppState s) => s.Feature("viewer");
    private static bool IsOpen(AppState s) => V(s).GetProperty("open").GetBoolean();
    private static string? Path(AppState s) => V(s).TryGetProperty("path", out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;

    [Fact]
    public async Task EnterOpensItArrowsStepWithoutWrapAndEscCloses()
    {
        using var fx = Fixture.Make(new Dictionary<string, Fixture.Item> { ["notes.txt"] = "not a picture", ["Sub"] = Fixture.Dir });
        fx.Write("a.png", MediaFixtures.Png(40, 30));
        fx.Write("b.mp4", MediaFixtures.Clip());
        fx.Write("c.png", MediaFixtures.Png(60, 30));
        fx.Write("d.png", MediaFixtures.Png(30, 60));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitForElementAsync("list");
            await app.SelectAsync("entry:" + fx.At("b.mp4"));
            await app.WaitUntilStateAsync("b selected", s => s.Pane.SelectedNames.SequenceEqual(["b.mp4"]));
            await app.KeyAsync("enter");
            var open = await app.WaitUntilStateAsync("viewer open on b", s => IsOpen(s) && Path(s) == fx.At("b.mp4"), Long);
            app.KeyTarget = (nint)V(open).GetProperty("windowHandle").GetInt64();   // the viewer is a window of its own
            Assert.Equal(4, V(open).GetProperty("count").GetInt32());
            Assert.Equal("2 of 4", V(open).GetProperty("position").GetString());

            await app.KeyAsync("right");
            await app.WaitUntilStateAsync("c", s => Path(s) == fx.At("c.png"), Long);
            await app.KeyAsync("right");
            await app.WaitUntilStateAsync("d", s => Path(s) == fx.At("d.png"), Long);
            await app.KeyAsync("right");                       // no wrap
            var end = await app.WaitUntilStateAsync("stays on d", s => Path(s) == fx.At("d.png"), Long);
            Assert.False(V(end).GetProperty("canStepForward").GetBoolean());
            app.Screenshot("w_42-media-viewer", (nint)V(end).GetProperty("windowHandle").GetInt64());

            await app.KeyAsync("home");
            await app.WaitUntilStateAsync("home is a", s => Path(s) == fx.At("a.png"), Long);
            await app.KeyAsync("end");
            await app.WaitUntilStateAsync("end is d", s => Path(s) == fx.At("d.png"), Long);
            await app.KeyAsync("left");
            await app.WaitUntilStateAsync("left is c", s => Path(s) == fx.At("c.png"), Long);
            // the file view's selection follows the item on show
            await app.WaitUntilStateAsync("selection follows", s => s.Pane.SelectedNames.SequenceEqual(["c.png"]), Long);

            // F11 = full screen, Esc leaves it, a second Esc closes the viewer
            await app.KeyAsync("f11");
            var full = await app.WaitUntilStateAsync("full screen", s => V(s).GetProperty("fullScreen").GetBoolean(), Long);
            app.Screenshot("w_42-media-viewer-fullscreen", (nint)V(full).GetProperty("windowHandle").GetInt64());
            await app.KeyAsync("right");
            await app.WaitUntilStateAsync("still steps in full screen", s => Path(s) == fx.At("d.png"), Long);
            await app.KeyAsync("escape");
            var back = await app.WaitUntilStateAsync("esc leaves full screen", s => IsOpen(s) && !V(s).GetProperty("fullScreen").GetBoolean(), Long);
            Assert.True(IsOpen(back));
            await app.KeyAsync("escape");
            await app.WaitUntilStateAsync("esc closes", s => !IsOpen(s), Long);
        });
    }
}
