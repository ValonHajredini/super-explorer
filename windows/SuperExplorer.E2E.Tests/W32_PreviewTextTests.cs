using System.Text;
using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_32 · Text, code and Markdown in the preview pane. Fixture folders only. Everything runs through commands and the driver's state,
/// so no test needs the window in front.
/// </summary>
public class W32_PreviewTextTests(ITestOutputHelper output)
{
    private static JsonElement Preview(AppState state) => state.Feature("preview");
    private static JsonElement Text(AppState state) => Preview(state).GetProperty("rendererState");
    private static string? Str(JsonElement e, string name) => e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;

    private const string Swift = "import Foundation\n\n/// A job.\nstruct Job: Codable {\n    let name: String = \"plan\"\n    var keep = 7\n    func run() -> Bool { return true } // done\n}\n";

    private const string Notes =
        "# Weekly notes\n\nSome **bold**, *italic* and `code`, a [design](https://example.com/design), a [local](./other.md) and ![tracker](https://example.com/pixel.png).\n\n" +
        "- [ ] Finish design\n- [x] Split view\n- plain\n\n" +
        "| Key | Action |\n| --- | --- |\n| Space | Peek |\n| Ctrl+F | Find |\n\n" +
        "```swift\nlet x = 1\n```\n\n> quoted\n\n---\n\n<script>window.pwned = true</script>\n";

    private static Fixture Folder()
    {
        var fx = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["main.swift"] = Swift, ["notes.md"] = Notes, ["plain.txt"] = "first line\nsecond line\nthird Line with line twice line\n",
            ["empty.txt"] = "", ["Beta"] = Fixture.Dir,
        });
        fx.Write("blob.txt", new byte[] { 0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x01, 0x02 });
        return fx;
    }

    private static async Task Show(SuperExplorerApp app)
    {
        await app.CommandAsync("preview.toggle");
        await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
    }

    private static Task<AppState> Open(SuperExplorerApp app, Fixture fx, string name, string ready = "ready") =>
        Select(app, fx, name).ContinueWith(_ => app.WaitUntilStateAsync("the text of " + name, s =>
            Str(Preview(s), "renderer") == "preview.text" && Str(Preview(s), "title") == name && Str(Text(s), "state") == ready)).Unwrap();

    private static async Task Select(SuperExplorerApp app, Fixture fx, string name) => await app.SelectAsync("entry:" + fx.At(name));

    [Fact]
    public async Task CodeIsColouredAndNumbered()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "main.swift");
            var text = Text(state);
            Assert.Equal("code", Str(text, "mode"));
            Assert.Equal("swift", Str(text, "language"));
            Assert.Equal(8, text.GetProperty("lines").GetInt32());
            Assert.True(text.GetProperty("gutter").GetProperty("visible").GetBoolean());
            Assert.Equal(2, text.GetProperty("gutter").GetProperty("digits").GetInt32());
            var tokens = text.GetProperty("tokens");
            Assert.True(tokens.GetProperty("keyword").GetInt32() >= 6);
            Assert.True(tokens.GetProperty("comment").GetInt32() >= 2);
            Assert.True(tokens.GetProperty("string").GetInt32() >= 1);
            Assert.True(tokens.GetProperty("number").GetInt32() >= 1);
            Assert.StartsWith("import Foundation", Str(text, "string"));
            Assert.Null(Str(text, "note"));
            Assert.NotNull(app.Element("preview.text.view"));
            state = await app.WaitUntilStateAsync("the Lines row", s =>
                Preview(s).GetProperty("rows").EnumerateArray().Any(r => r.GetProperty("label").GetString() == "Lines"));
            Assert.Equal("8", Preview(state).GetProperty("rows").EnumerateArray().First(r => r.GetProperty("label").GetString() == "Lines").GetProperty("value").GetString());
            app.Screenshot("w_32-preview-text");

            // plain text has no numbers and no colours
            state = await Open(app, fx, "plain.txt");
            Assert.Equal("plain", Str(Text(state), "mode"));
            Assert.False(Text(state).GetProperty("gutter").GetProperty("visible").GetBoolean());
            Assert.Equal(0, Text(state).GetProperty("tokens").EnumerateObject().Count());
        });
    }

    [Fact]
    public async Task MarkdownRendersAndSwitchesToSource()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "notes.md");
            var text = Text(state);
            Assert.Equal("rendered", Str(text, "mode"));
            var md = text.GetProperty("markdown");
            Assert.Equal(1, md.GetProperty("headings").GetInt32());
            Assert.Equal(1, md.GetProperty("tables").GetInt32());
            Assert.Equal(1, md.GetProperty("tasksOpen").GetInt32());
            Assert.Equal(1, md.GetProperty("tasksDone").GetInt32());
            Assert.Equal(1, md.GetProperty("codeBlocks").GetInt32());
            Assert.Equal(1, md.GetProperty("quotes").GetInt32());
            Assert.Equal(1, md.GetProperty("rules").GetInt32());
            Assert.Equal(1, md.GetProperty("links").GetInt32());      // the web address
            Assert.Equal(1, md.GetProperty("inertLinks").GetInt32()); // the relative path is only text
            Assert.Equal(1, md.GetProperty("images").GetInt32());     // drawn as its alt text, never loaded
            Assert.Equal(1, md.GetProperty("htmlBlocks").GetInt32()); // the script is shown as text
            Assert.NotNull(app.Element("preview.text.rendered"));
            Assert.Contains(app.Elements(), e => e.Name == "Source"); // the Rendered / Source switch
            app.Screenshot("w_32-preview-markdown");

            // a link only asks; under test nothing is launched
            await app.SendAsync("preview.text.click-link");
            state = await app.WaitUntilStateAsync("the question is up", s => Text(s).GetProperty("linkQuestionOpen").GetBoolean());
            Assert.Equal("https://example.com/design", Text(state).GetProperty("asked").EnumerateArray().Single().GetString());
            await app.SendAsync("preview.text.answer-link", new Dictionary<string, object?> { ["answer"] = "open" });
            state = await app.WaitUntilStateAsync("answered", s => !Text(s).GetProperty("linkQuestionOpen").GetBoolean());
            Assert.StartsWith("open:https://example.com/design", Str(Text(state), "lastLink"));

            // View ▸ Show Markdown source; the choice is remembered
            var menu = await app.MenuAsync(["View", "Show Markdown source"], perform: false);
            Assert.True(menu.Found);
            await app.CommandAsync("preview.text.toggle-markdown");
            state = await app.WaitUntilStateAsync("the source", s => Str(Text(s), "mode") == "source");
            Assert.True(Text(state).GetProperty("gutter").GetProperty("visible").GetBoolean());
            Assert.True(Text(state).GetProperty("tokens").GetProperty("heading").GetInt32() >= 1);
            Assert.Equal(JsonValueKind.Null, Text(state).GetProperty("markdown").ValueKind);
            Assert.Contains("\"markdownMode\":\"source\"", File.ReadAllText(Path.Combine(app.UserData, "settings", "previewtext.json")));
            await Open(app, fx, "main.swift");
            state = await Open(app, fx, "notes.md");
            Assert.Equal("source", Str(Text(state), "mode"));
            await app.CommandAsync("preview.text.toggle-markdown");
            await app.WaitUntilStateAsync("rendered again", s => Str(Text(s), "mode") == "rendered");
        });
    }

    [Fact]
    public async Task TheCapsSayWhichOneApplied()
    {
        using var fx = Folder();
        fx.Write("many.log", string.Join('\n', Enumerable.Range(0, 25_000).Select(i => "line " + i)));
        fx.Write("huge.txt", string.Concat(Enumerable.Repeat("0123456789abcdef0123456789abcdef\n", 40_000))); // 1.3 MB
        fx.Write("wide.txt", "short\n" + new string('x', 9_000) + "\nend\n");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "many.log");
            Assert.Equal(20_000, Text(state).GetProperty("shownLines").GetInt32());
            Assert.True(Text(state).GetProperty("lineLimited").GetBoolean());
            Assert.Equal("Showing the first 20,000 lines", Str(Text(state), "note"));
            Assert.True(Text(state).GetProperty("mounted").GetInt32() < 200, "only the screenful is mounted");

            state = await Open(app, fx, "huge.txt");
            Assert.True(Text(state).GetProperty("byteLimited").GetBoolean());
            Assert.Equal("Showing the first 1 MB", Str(Text(state), "note"));

            state = await Open(app, fx, "wide.txt");
            Assert.Equal(1, Text(state).GetProperty("linesCut").GetInt32());
            Assert.Contains("long line was cut", Str(Text(state), "note"));
        });
    }

    [Fact]
    public async Task BinaryEmptyAndUnreadableFilesSayWhy()
    {
        using var fx = Folder();
        fx.Write("locked.txt", "secret");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "blob.txt", "binary");
            Assert.Equal("Binary file", Str(Text(state), "message"));
            Assert.NotNull(app.Element("preview.message"));

            state = await Open(app, fx, "empty.txt", "empty");
            Assert.Equal("This file is empty.", Str(Text(state), "message"));

            using var hold = new FileStream(fx.At("locked.txt"), FileMode.Open, FileAccess.ReadWrite, FileShare.None);
            state = await Open(app, fx, "locked.txt", "unreadable");
            Assert.Equal("This file can’t be read.", Str(Text(state), "message"));
        });
    }

    [Fact]
    public async Task FindMarksTheMatchesInTheShownText()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await Open(app, fx, "plain.txt");
            Assert.True(await app.CommandAsync("preview.text.find"));
            await app.WaitUntilStateAsync("the find bar", s => Text(s).GetProperty("find").GetProperty("shown").GetBoolean());
            await app.SendAsync("preview.text.e2e-find", new Dictionary<string, object?> { ["query"] = "LINE" });
            var state = await app.WaitUntilStateAsync("matches", s => Text(s).GetProperty("find").GetProperty("count").GetInt32() == 5);
            var find = Text(state).GetProperty("find");
            Assert.Equal(1, find.GetProperty("current").GetInt32());
            Assert.Equal("1 of 5", Str(find, "label"));
            Assert.True(find.GetProperty("highlighted").GetInt32() >= 1);
            app.Screenshot("w_32-preview-find");

            await app.SendAsync("preview.text.e2e-find", new Dictionary<string, object?> { ["step"] = 1 });
            state = await app.WaitUntilStateAsync("the next match", s => Text(s).GetProperty("find").GetProperty("current").GetInt32() == 2);
            await app.SendAsync("preview.text.e2e-find", new Dictionary<string, object?> { ["step"] = -1 });
            await app.SendAsync("preview.text.e2e-find", new Dictionary<string, object?> { ["step"] = -1 });
            await app.WaitUntilStateAsync("wraps to the last", s => Text(s).GetProperty("find").GetProperty("current").GetInt32() == 5);

            await app.SendAsync("preview.text.e2e-find", new Dictionary<string, object?> { ["query"] = "zzz" });
            state = await app.WaitUntilStateAsync("no matches", s => Str(Text(s).GetProperty("find"), "label") == "No matches");

            // Find in rendered Markdown goes to the source, where the text is
            await Open(app, fx, "notes.md");
            await app.CommandAsync("preview.text.find");
            await app.WaitUntilStateAsync("the source with the find bar", s => Str(Text(s), "mode") == "source" && Text(s).GetProperty("find").GetProperty("shown").GetBoolean());
            await app.CommandAsync("preview.text.toggle-markdown");
        });
    }

    [Fact]
    public async Task ArrowingFastThroughManyFilesReadsOnlyWhatIsNeeded()
    {
        using var fx = Fixture.Make();
        for (var i = 0; i < 200; i++) File.WriteAllText(fx.At($"f{i:D4}.txt"), "text " + i);
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            await app.SelectAsync("entry:" + fx.At("f0000.txt"));
            await app.WaitUntilStateAsync("first read", s => s.Feature("preview-text").GetProperty("loader").GetProperty("loaded").GetInt32() >= 1);
            for (var i = 0; i < 40; i++) await app.KeyAsync("down");
            var state = await app.WaitUntilStateAsync("settled on the last one", s =>
                Str(Preview(s), "title") == "f0040.txt" && Str(Text(s), "state") == "ready" && s.Feature("preview-text").GetProperty("loader").GetProperty("inFlight").GetInt32() == 0);
            var loader = state.Feature("preview-text").GetProperty("loader");
            output.WriteLine(loader.ToString());
            Assert.True(loader.GetProperty("peakInFlight").GetInt32() <= 2);
            Assert.Equal(1, loader.GetProperty("liveRenderers").GetInt32());
        }, env: new Dictionary<string, string> { ["SE_PREVIEW_DELAY_MS"] = "150" });
    }

    [Fact]
    public async Task CopyTextFromTheMoreMenu()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await Show(app);
            var state = await Open(app, fx, "plain.txt");
            var actions = Preview(state).GetProperty("actions").EnumerateArray().Select(a => a.GetProperty("id").GetString()).ToList();
            Assert.Contains("preview.text.copy", actions);
        });
    }
}
