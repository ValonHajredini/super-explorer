using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_04 · What only a real keyboard and mouse can prove: the Alt shortcuts, the mouse's side buttons, holding Back, Ctrl+L, a
/// click beside the crumbs and Enter in the path field. Each block holds the machine's input for a moment.
/// </summary>
public class W04_RealInputTests
{
    private static Task At(SuperExplorerApp app, string folder) => app.WaitUntilStateAsync(
        "the folder " + folder, s => s.Pane.Path == folder && s.Pane.LoadState == "loaded");

    private static Task Selected(SuperExplorerApp app, params string[] names) => app.WaitUntilStateAsync(
        $"[{string.Join(", ", names)}] selected", s => s.Pane.SelectedNames.Order().SequenceEqual(names.Order()));

    [Fact]
    public async Task AltArrowsAndTheMouseSideButtonsWalk()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Top/Middle/Bottom/leaf.txt"] = "x" });
        var top = fixture.At("Top");
        var middle = fixture.At("Top/Middle");
        var bottom = fixture.At("Top/Middle/Bottom");

        await SuperExplorerApp.WithAppAsync(top, async app =>
        {
            await app.DoubleClickAsync("entry:" + middle);
            await At(app, middle);
            await app.DoubleClickAsync("entry:" + bottom);
            await At(app, bottom);

            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("alt+left");
                await At(app, middle);
                await app.KeyAsync("alt+right");
                await At(app, bottom);
                await app.KeyAsync("alt+up");
                await At(app, middle);
                await Selected(app, "Bottom");
            });

            // the side buttons, over the file list
            await app.ClickAsync("list", button: MouseButton.Back);
            await At(app, bottom);
            await app.ClickAsync("list", button: MouseButton.Back);
            await At(app, middle);
            await app.ClickAsync("list", button: MouseButton.Forward);
            await At(app, bottom);
        });
    }

    [Fact]
    public async Task HoldingBackListsTheHistory()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Top/Middle/Bottom/leaf.txt"] = "x" });
        var top = fixture.At("Top");
        var middle = fixture.At("Top/Middle");
        var bottom = fixture.At("Top/Middle/Bottom");

        await SuperExplorerApp.WithAppAsync(top, async app =>
        {
            await app.InvokeAsync("entry:" + middle);
            await At(app, middle);
            await app.InvokeAsync("entry:" + bottom);
            await At(app, bottom);

            await app.WithInputAsync(async () =>
            {
                await app.HoldAsync("toolbar.go.back", () => app.WaitForElementAsync("history:0"));
                // letting go neither walks a step nor closes the list
                var elements = await app.WaitUntilAsync("the history stays", e => e.WithId("history:0") != null);
                Assert.Equal(["Middle", "Top"], elements.Where(e => e.Id.StartsWith("history:")).Select(e => e.Name));
                Assert.Equal(bottom, (await app.StateAsync()).Pane.Path);
                await app.ClickAsync("history:0");
            });
            await At(app, top);

            // a short click is one step
            await app.ClickAsync("toolbar.go.forward");
            await At(app, middle);
        });
    }

    [Fact]
    public async Task CtrlLAClickBesideTheCrumbsAndEnterTypeAPath()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Projects/res/notes.txt"] = "x", ["Projects/reports"] = Fixture.Dir });
        var reports = fixture.At("Projects/reports");

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Projects"));
            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("ctrl+l");
                await app.WaitUntilStateAsync("the field has the keyboard", s => s.Window.Focused == "pathbar.field");
                Assert.Equal(fixture.Path, app.Value("pathbar.field"));

                // the whole path is selected: typing replaces it; Enter goes exactly there, not to the first suggestion
                await app.TypeAsync(fixture.At("Projects/res"));
                await app.WaitForElementAsync("suggestion:" + reports.Replace("reports", "res"));
                await app.KeyAsync("enter");
                await At(app, fixture.At("Projects/res"));
                await app.WaitUntilAsync("the crumbs are back", e => e.WithId("pathbar.field") == null && e.WithId("pathbar") != null);
            });

            // beside the last crumb
            var elements = await app.WaitUntilAsync("the last crumb", e => e.WithId("crumb:" + fixture.At("Projects/res")) is { Bounds.IsEmpty: false });
            var crumb = elements.WithId("crumb:" + fixture.At("Projects/res"))!.Bounds;
            await app.WithInputAsync(async () =>
            {
                await app.ClickAtAsync(crumb.Right + 40, crumb.Top + crumb.Height / 2);
                await app.WaitUntilStateAsync("the field again", s => s.Window.Focused == "pathbar.field");
                await app.KeyAsync("escape");
                await app.WaitUntilAsync("cancelled", e => e.WithId("pathbar.field") == null);
                Assert.Equal(fixture.At("Projects/res"), (await app.StateAsync()).Pane.Path);
            });
        });
    }
}
