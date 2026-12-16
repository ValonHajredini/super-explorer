using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_37 · Peek at a file with Space. Real keys through SendInput (the file view has the keyboard at launch, nothing is clicked first); the
/// selection is made through UI Automation. The picture is a preview-pane renderer, else Windows' own preview handler (an .rtf has one
/// on every Windows), else the info card.
/// </summary>
public class W37_PeekTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(30);
    private static JsonElement Peek(AppState s) => s.Feature("peek");
    private static bool IsOpen(AppState s) => Peek(s).GetProperty("open").GetBoolean();
    private static string? Str(AppState s, string name) =>
        Peek(s).TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;

    private static Fixture Folder() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["alpha.txt"] = "first file\nwith two lines", ["beta.txt"] = "second file", ["gamma.txt"] = "third file",
        ["my notes.txt"] = "notes", ["my file.txt"] = "file",
        ["letter.rtf"] = @"{\rtf1\ansi\deff0 {\fonttbl{\f0 Segoe UI;}}\f0\fs32 Hello from the peek window\par}",
        ["thing.zzz9"] = "no renderer and no handler", ["Sub"] = Fixture.Dir,
    });

    [Fact]
    public async Task SpaceOpensItArrowsFollowAndSpaceOrEscCloses()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitForElementAsync("list");
            await app.SelectAsync("entry:" + fx.At("alpha.txt"));
            await app.WaitUntilStateAsync("alpha selected", s => s.Pane.SelectedNames.SequenceEqual(["alpha.txt"]));

            await app.KeyAsync("space");
            var open = await app.WaitUntilStateAsync("peek is open on alpha", s => IsOpen(s) && Str(s, "path") == fx.At("alpha.txt"), Long);
            Assert.Equal("renderer", Str(open, "source")); // the preview pane's text renderer draws it
            Assert.Equal("preview.text", Str(open, "renderer"));
            Assert.Equal("alpha.txt", Str(open, "title"));
            Assert.True(Peek(open).GetProperty("width").GetDouble() > 400);
            Assert.Equal(0, open.Pane.SelectedNames.Count(n => n != "alpha.txt")); // it did not touch the selection

            // the arrows move the selection and the window follows
            await app.KeyAsync("down");
            var followed = await app.WaitUntilStateAsync("peek follows the selection", s =>
                IsOpen(s) && s.Pane.SelectedNames.Count == 1 && Str(s, "path") == fx.At(s.Pane.SelectedNames[0]) && s.Pane.SelectedNames[0] != "alpha.txt", Long);
            Assert.True(Peek(followed).GetProperty("follows").GetInt32() >= 1);
            await app.KeyAsync("down");
            await app.WaitUntilStateAsync("it follows again", s => IsOpen(s) && Str(s, "path") == fx.At(s.Pane.SelectedNames[0]) && s.Pane.SelectedNames[0] != followed.Pane.SelectedNames[0], Long);
            app.Screenshot("w_37-peek-text");

            // Space closes it, Space opens it again, Esc closes it
            await app.KeyAsync("space");
            await app.WaitUntilStateAsync("space closes", s => !IsOpen(s), Long);
            await app.KeyAsync("space");
            await app.WaitUntilStateAsync("space opens", IsOpen, Long);
            await app.KeyAsync("escape");
            var closed = await app.WaitUntilStateAsync("esc closes", s => !IsOpen(s), Long);
            Assert.Equal(2, Peek(closed).GetProperty("closes").GetInt32());
        });
    }

    [Fact]
    public async Task NothingSelectedPeeksAtTheFolderAndAFileNobodyClaimsGetsTheCard()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitForElementAsync("list");
            await app.CommandAsync("peek.toggle");
            var folder = await app.WaitUntilStateAsync("the folder is peeked at", s => IsOpen(s) && Str(s, "source") == "card", Long);
            Assert.Equal(fx.Path, Str(folder, "path"), ignoreCase: true);
            Assert.Contains("items", Str(folder, "subtitle"));
            await app.CommandAsync("peek.toggle");
            await app.WaitUntilStateAsync("closed", s => !IsOpen(s), Long);

            await app.SelectAsync("entry:" + fx.At("thing.zzz9"));
            await app.KeyAsync("space");
            var card = await app.WaitUntilStateAsync("the card", s => IsOpen(s) && Str(s, "path") == fx.At("thing.zzz9"), Long);
            Assert.Equal("card", Str(card, "source"));
            Assert.Equal("card", Str(card, "renderer"));
            app.Screenshot("w_37-peek-card");
        });
    }

    [Fact]
    public async Task AFileTypeWithNoRendererUsesWindowsOwnPreviewHandler()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitForElementAsync("list");
            await app.SelectAsync("entry:" + fx.At("letter.rtf"));
            await app.KeyAsync("space");
            var open = await app.WaitUntilStateAsync("the RTF is peeked at", s => IsOpen(s) && Str(s, "path") == fx.At("letter.rtf"), Long);
            Assert.Equal("shellhandler", Str(open, "source"));
            var handled = await app.WaitUntilStateAsync("the handler is hosted", s => Peek(s).GetProperty("handler").ValueKind == JsonValueKind.Object, Long);
            var handler = Peek(handled).GetProperty("handler");
            Assert.Contains("RTF", handler.GetProperty("name").GetString());
            Assert.True(handler.GetProperty("bounds").GetProperty("w").GetInt32() > 300);
            await app.WaitUntilStateAsync("the handler made its window", s => Peek(s).GetProperty("handler").GetProperty("drawn").GetBoolean(), Long); // its own process draws the text
            app.Screenshot("w_37-peek-handler");
            await app.KeyAsync("escape");
            await app.WaitUntilStateAsync("closed", s => !IsOpen(s), Long);
        });
    }

    [Fact]
    public async Task ASpaceInsideAWordIsPartOfTheNameAndATextBoxKeepsItsSpace()
    {
        using var fx = Folder();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitForElementAsync("list");
            await app.TypeAsync("my n");
            await app.WaitUntilStateAsync("my notes.txt selected", s => s.Pane.SelectedNames.SequenceEqual(["my notes.txt"]));
            var typing = await app.StateAsync();
            Assert.False(IsOpen(typing)); // the Space was part of the name
            Assert.Equal(0, Peek(typing).GetProperty("opens").GetInt32());

            // after the pause the Space is peek's again
            await app.WaitUntilAsync("the pause ends the word", _ =>
                !app.StateAsync(light: true).GetAwaiter().GetResult().Feature("type-select").GetProperty("inProgress").GetBoolean());
            await app.KeyAsync("space");
            await app.WaitUntilStateAsync("space peeks now", s => IsOpen(s) && Str(s, "path") == fx.At("my notes.txt"), Long);
            await app.KeyAsync("space");
            await app.WaitUntilStateAsync("closed", s => !IsOpen(s), Long);

            // a name being edited keeps its Space (and its Esc)
            await app.CommandAsync("file.rename");
            await app.WaitForElementAsync("rename.box");
            await app.KeyAsync("space");
            await app.KeyAsync("escape");
            await app.WaitUntilAsync("the rename ended", _ => app.Element("rename.box") == null);
            var after = await app.StateAsync();
            Assert.False(IsOpen(after));
            Assert.Equal(1, Peek(after).GetProperty("opens").GetInt32()); // only the one deliberate open
        });
    }
}
