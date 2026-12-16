using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_29 · Type a name to select it, in every view that exists (details and icons; columns and gallery come with w_36 / w_37).
/// Real keys through SendInput: nothing is clicked first, the view has the keyboard when it opens.
/// </summary>
public class W29_TypeToSelectTests
{
    private static Fixture Folder() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Alpha.txt"] = "x", ["Beta.txt"] = "x", ["Home"] = Fixture.Dir, ["Hotel.txt"] = "x", ["Images"] = Fixture.Dir,
        ["Résumé.pdf"] = "x", ["my file.txt"] = "x", ["my notes.txt"] = "x", ["Zulu.txt"] = "x",
    });

    private static Task Selected(SuperExplorerApp app, string name) =>
        app.WaitUntilStateAsync($"{name} selected", s => s.Pane.SelectedNames.SequenceEqual([name]));

    private static JsonElement TypeState(AppState state) => state.Feature("type-select");

    private static async Task RunIn(SuperExplorerApp app, string folder, string mode)
    {
        var name = Path.GetFileName(folder);
        if (mode == "icon")
        {
            await app.InvokeAsync("toolbar.view.menu");
            await app.InvokeAsync("toolbar.view.as-icons");
        }
        await app.WaitUntilStateAsync($"{name} as {mode}", s => s.Pane.ViewMode == mode && s.Pane.LoadState == "loaded");
        await app.WaitForElementAsync(mode == "icon" ? "icon-grid" : "list");
    }

    [Theory]
    [InlineData("list")]
    [InlineData("icon")]
    public async Task TypingSelectsTheNameWithNoClickFirst(string mode)
    {
        using var fixture = Folder();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await RunIn(app, fixture.Path, mode);
            await app.WithInputAsync(async () =>
            {
                await app.TypeAsync("ho");
                await Selected(app, "Home"); // a name that starts with it, top of the list first
                await app.TypeAsync("t");
                await Selected(app, "Hotel.txt");

                await Task.Delay(1300); // a pause: the next key starts a new word
                await app.TypeAsync("z");
                await Selected(app, "Zulu.txt");
                await Task.Delay(1300);

                // case and accents are ignored: "RESUME" finds Résumé.pdf
                await app.TypeAsync("RESUME");
                await Selected(app, "Résumé.pdf");
                await Task.Delay(1300);

                // no name starts with it: the nearest one
                await app.TypeAsync("hoem");
                await Selected(app, "Home");
                await Task.Delay(1300);
                await app.TypeAsync("xome");
                await Selected(app, "Home");
                await Task.Delay(1300);

                // a Space inside a word is part of the name
                await app.TypeAsync("my n");
                await Selected(app, "my notes.txt");
                var state = TypeState(await app.StateAsync(light: true));
                Assert.Equal("my n", state.GetProperty("word").GetString());
                Assert.True(state.GetProperty("inProgress").GetBoolean());
            });
            await app.WaitUntilAsync("the pause ends the word", _ =>
                !TypeState(app.StateAsync(light: true).GetAwaiter().GetResult()).GetProperty("inProgress").GetBoolean());
            if (mode == "list") app.Screenshot("w_29-type-to-select");
        });
    }

    [Fact]
    public async Task ASpaceAloneIsNotTheStartOfAWordAndARenameBoxIsNotHijacked()
    {
        using var fixture = Folder();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("list");
            await app.WithInputAsync(async () =>
            {
                await app.TypeAsync("be");
                await Selected(app, "Beta.txt");
                await Task.Delay(1300);
                await app.TypeAsync(" ");
                await Task.Delay(200);
                Assert.Equal("be", TypeState(await app.StateAsync(light: true)).GetProperty("word").GetString()); // no new word was started
                await Selected(app, "Beta.txt");
            });
            var before = TypeState(await app.StateAsync(light: true)).GetProperty("selections").GetInt32();

            Assert.True(await app.CommandAsync("file.rename"));
            await app.WaitForElementAsync("rename.box");
            app.SetText("rename.box", "");
            await app.WithInputAsync(async () =>
            {
                await app.TypeAsync("zulu");
            });
            var after = TypeState(await app.StateAsync(light: true)).GetProperty("selections").GetInt32();
            Assert.Equal(before, after);
            Assert.Equal(["Beta.txt"], (await app.StateAsync(light: true)).Pane.SelectedNames);
        });
    }
}
