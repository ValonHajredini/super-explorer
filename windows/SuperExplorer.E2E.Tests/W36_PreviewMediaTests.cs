using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_36 · video and audio in the preview pane. The files are made in the test (<see cref="MediaFixtures"/>); every player is muted with
/// volume 0 under test mode, so nothing is heard. Playing goes through the command View ▸ Play (the same call the player's own button makes).
/// </summary>
public class W36_PreviewMediaTests(ITestOutputHelper output)
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(40);
    private static JsonElement Preview(AppState s) => s.Feature("preview");
    private static JsonElement Renderer(AppState s) => Preview(s).GetProperty("rendererState");
    private static JsonElement Media(AppState s) => s.Feature("preview-media");
    private static string? Str(JsonElement e, string name) => e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;
    private static bool Flag(JsonElement e, string name) => e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.True;
    private static string? Row(AppState s, string label) =>
        Preview(s).GetProperty("rows").EnumerateArray().Where(r => r.GetProperty("label").GetString() == label).Select(r => r.GetProperty("value").GetString()).FirstOrDefault();

    private static async Task Show(SuperExplorerApp app)
    {
        if (!Preview(await app.StateAsync()).GetProperty("shown").GetBoolean()) await app.CommandAsync("preview.toggle");
        await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
    }

    private static async Task<AppState> Open(SuperExplorerApp app, Fixture fx, string name, string phase = "ready")
    {
        await app.SelectAsync("entry:" + fx.At(name));
        return await app.WaitUntilStateAsync($"{name} is up", s => Str(Preview(s), "renderer") == "preview.media" && Str(Preview(s), "title") == name
            && Str(Renderer(s), "phase") == phase, Long);
    }

    private static Fixture Folder()
    {
        var fx = Fixture.Make();
        fx.Write("clip.mp4", MediaFixtures.Clip());
        fx.Write("tone.wav", MediaFixtures.Wav());
        fx.Write("song.mp3", MediaFixtures.Mp3("Blue Hour", "The Fixtures", "Test Pattern"));
        return fx;
    }

    private static async Task Play(SuperExplorerApp app)
    {
        await app.CommandAsync("preview.media.play-pause");
        await app.WaitUntilStateAsync("it plays", s => Renderer(s).GetProperty("playing").GetBoolean() && Renderer(s).GetProperty("position").GetDouble() > 0.05, Long);
    }

    [Fact]
    public async Task AVideoShowsItsPosterAndWaitsToBePlayed()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "clip.mp4");
            var r = Renderer(state);
            Assert.Equal("video", Str(r, "presentation"));
            Assert.True(Flag(r, "posterVisible"));
            Assert.False(r.GetProperty("playing").GetBoolean()); // nothing autoplays
            Assert.Equal(0, r.GetProperty("position").GetDouble());
            Assert.False(r.GetProperty("autoPlay").GetBoolean());
            Assert.True(r.GetProperty("muted").GetBoolean()); // test mode never makes a sound
            Assert.Equal(0, r.GetProperty("volume").GetDouble());
            Assert.Equal("0:02", Row(state, "Duration"));
            Assert.Equal("160 × 96", Row(state, "Dimensions"));
            Assert.Equal("10 fps", Row(state, "Frame rate"));
            Assert.Equal("H.264, AAC", Row(state, "Codecs"));
            Assert.NotNull(app.Element("preview.media.player"));
            app.Screenshot("w_36-video");

            await Play(app);
            Assert.Equal(1, Media(await app.StateAsync()).GetProperty("playing").GetInt32());
            await app.CommandAsync("preview.media.play-pause"); // pause
            await app.WaitUntilStateAsync("paused", s => !Renderer(s).GetProperty("playing").GetBoolean());
            Assert.Equal(0, Media(await app.StateAsync()).GetProperty("playing").GetInt32());
        });
    }

    [Fact]
    public async Task AudioShowsItsCoverAndTags()
    {
        using var fx = Folder();
        fx.Write("plain.mp3", MediaFixtures.Mp3("No Cover", "Nobody", "None", cover: false));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "song.mp3");
            var r = Renderer(state);
            Assert.Equal("audio", Str(r, "presentation"));
            Assert.Equal("Blue Hour", Str(r, "title"));
            Assert.Equal("The Fixtures", Str(r, "artist"));
            Assert.Equal("Test Pattern", Str(r, "album"));
            Assert.True(Flag(r, "hasCover"));
            Assert.False(r.GetProperty("playing").GetBoolean());
            Assert.Equal("MP3", Row(state, "Codecs"));
            Assert.NotNull(Row(state, "Duration"));
            Assert.NotNull(app.Element("preview.media.title"));
            app.Screenshot("w_36-audio");

            state = await Open(app, fx, "plain.mp3");
            Assert.False(Flag(Renderer(state), "hasCover")); // no cover: the card shows its placeholder
            Assert.Equal("No Cover", Str(Renderer(state), "title"));

            state = await Open(app, fx, "tone.wav");
            r = Renderer(state);
            Assert.Equal("audio", Str(r, "presentation"));
            Assert.Equal("PCM", Row(state, "Codecs"));
            Assert.Equal("0:02", Row(state, "Duration"));
            Assert.Null(Row(state, "Dimensions"));
            await Play(app);
        });
    }

    [Fact]
    public async Task AnotherSelectionStopsThePlayerAndANewFileStartsPaused()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await Open(app, fx, "clip.mp4");
            await Play(app);
            var state = await Open(app, fx, "tone.wav");
            Assert.False(Renderer(state).GetProperty("playing").GetBoolean());
            Assert.Equal(0, Renderer(state).GetProperty("position").GetDouble());
            Assert.Equal(0, Media(state).GetProperty("playing").GetInt32());
            Assert.Equal(1, Media(state).GetProperty("live").GetInt32()); // the video's player was let go

            // back to the video: a fresh player at 0:00, paused
            state = await Open(app, fx, "clip.mp4");
            Assert.False(Renderer(state).GetProperty("playing").GetBoolean());
            Assert.Equal(0, Renderer(state).GetProperty("position").GetDouble());
        });
    }

    [Fact]
    public async Task HidingThePaneStopsThePlayerAndShowingItAgainStartsPaused()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await Open(app, fx, "clip.mp4");
            await Play(app);
            await app.CommandAsync("preview.toggle");
            var state = await app.WaitUntilStateAsync("the pane is hidden", s => !Preview(s).GetProperty("shown").GetBoolean());
            await app.WaitUntilStateAsync("no player is left", s => Media(s).GetProperty("playing").GetInt32() == 0 && Media(s).GetProperty("live").GetInt32() == 0);
            await app.CommandAsync("preview.toggle");
            state = await app.WaitUntilStateAsync("a fresh player", s => Str(Preview(s), "renderer") == "preview.media" && Str(Renderer(s), "phase") == "ready");
            Assert.False(Renderer(state).GetProperty("playing").GetBoolean());
            Assert.Equal(0, Renderer(state).GetProperty("position").GetDouble());
        });
    }

    [Fact]
    public async Task AnotherTabAndAMinimisedWindowStopThePlayer()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await Open(app, fx, "clip.mp4");
            await Play(app);

            // another tab comes forward: the first tab's player is no longer on show
            await app.CommandAsync("tab.new");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2 && s.Window.ActiveTab == 1);
            await app.WaitUntilStateAsync("the player stopped", s => Media(s).GetProperty("playing").GetInt32() == 0, Long);
            await app.CommandAsync("tab.previous");
            var state = await app.WaitUntilStateAsync("back on the first tab", s => s.Window.ActiveTab == 0 && Str(Renderer(s), "phase") == "ready");
            Assert.False(Renderer(state).GetProperty("playing").GetBoolean()); // coming back does not resume
            Assert.Equal("tab", Str(Renderer(state), "lastStop"));

            // the window is minimised while it plays
            await Play(app);
            await app.SendAsync("preview-media.e2e-minimize");
            await app.WaitUntilStateAsync("the player stopped", s => Media(s).GetProperty("playing").GetInt32() == 0, Long);
            await app.SendAsync("preview-media.e2e-restore");
            state = await app.WaitUntilStateAsync("restored", s => Str(Renderer(s), "phase") == "ready");
            Assert.False(Renderer(state).GetProperty("playing").GetBoolean());
            Assert.Equal("minimised", Str(Renderer(state), "lastStop"));
        });
    }

    [Fact]
    public async Task OnlyOnePlayerSoundsAtATime()
    {
        using var fx = Folder();
        fx.Write("long.wav", MediaFixtures.Wav(120, 4000));
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await Open(app, fx, "long.wav");
            await Play(app);
            var first = (await app.StateAsync()).Window;

            // a second window on the same folder; its own file selected, its own player
            await app.CommandAsync("window.new");
            var two = await app.WaitUntilStateAsync("two windows", s => s.Windows.Count == 2);
            app.UseWindow(two.Windows.First(w => w.Handle != first.Handle));
            await app.SelectAsync("entry:" + fx.At("long.wav"));
            await app.WaitUntilStateAsync("a player in each window", s => Media(s).GetProperty("live").GetInt32() == 2, Long);
            Assert.Equal(1, Media(await app.StateAsync()).GetProperty("playing").GetInt32());

            // playing the second one (its own command, as its play button would) stops the first
            // (the command is dimmed until that player has probed its file)
            for (var tries = 0; tries < 200; tries++)
            {
                var ran = await app.SendAsync("command", new Dictionary<string, object?> { ["commandId"] = "preview.media.play-pause", ["window"] = 1 });
                if (ran.GetProperty("performed").GetBoolean()) break;
                await Task.Delay(100);
            }
            await app.WaitUntilStateAsync("the first one stopped", s => !Renderer(s).GetProperty("playing").GetBoolean(), Long);
            var state = await app.WaitUntilStateAsync("only the second plays", s => Media(s).GetProperty("playing").GetInt32() == 1, Long);
            Assert.Equal("other player", Str(Renderer(state), "lastStop"));
        });
    }

    [Fact]
    public async Task AFileThatCannotBePlayedSaysSo()
    {
        using var fx = Folder();
        fx.Write("broken.mp4", "this is not a movie at all, only some words");
        fx.Write("broken.mp3", "neither is this a song");
        fx.Write("cut.mp4", MediaFixtures.Clip().AsSpan(0, 1500).ToArray());
        fx.Write("code.ts", "export const x: number = 1;");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "broken.mp4", "failed");
            Assert.StartsWith("This video can’t be played", Str(Renderer(state), "message"));
            Assert.Equal("message", Str(Renderer(state), "presentation"));
            Assert.NotNull(app.Element("preview.message"));
            app.Screenshot("w_36-unplayable");

            state = await Open(app, fx, "broken.mp3", "failed");
            Assert.StartsWith("This audio can’t be played", Str(Renderer(state), "message"));
            Assert.Null(Row(state, "Duration"));

            state = await Open(app, fx, "cut.mp4", "failed"); // truncated: no tracks
            Assert.StartsWith("This video can’t be played", Str(Renderer(state), "message"));

            // a TypeScript file is never a video
            await app.SelectAsync("entry:" + fx.At("code.ts"));
            state = await app.WaitUntilStateAsync("the text preview has it", s => Str(Preview(s), "title") == "code.ts");
            Assert.NotEqual("preview.media", Str(Preview(state), "renderer"));
        });
    }

    [Fact]
    public async Task ArrowingFastThroughManyFilesProbesOnlyWhatIsNeeded()
    {
        using var fx = Fixture.Make();
        var tone = MediaFixtures.Wav(1);
        for (var i = 0; i < 40; i++) fx.Write($"t{i:D3}.wav", tone);
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await app.SelectAsync("entry:" + fx.At("t000.wav"));
            await app.WaitUntilStateAsync("first probed", s => Media(s).GetProperty("probe").GetProperty("probed").GetInt32() >= 1, Long);
            for (var i = 0; i < 25; i++) await app.KeyAsync("down");
            var state = await app.WaitUntilStateAsync("settled", s => Str(Preview(s), "title") == "t025.wav" && Str(Renderer(s), "phase") == "ready"
                && Media(s).GetProperty("probe").GetProperty("inFlight").GetInt32() == 0, Long);
            var probe = Media(state).GetProperty("probe");
            output.WriteLine(probe.ToString());
            Assert.True(probe.GetProperty("peakInFlight").GetInt32() <= 2);
            Assert.True(probe.GetProperty("cancelled").GetInt32() > 0);
            Assert.Equal(1, Media(state).GetProperty("live").GetInt32());
        }, env: new Dictionary<string, string> { ["SE_PREVIEW_DELAY_MS"] = "200" });
    }
}
