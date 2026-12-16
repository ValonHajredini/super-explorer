using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_38 · The column view: walking, the preview column, live reloads of one column, widths, rename, drop. Fixtures only.</summary>
public class W38_ColumnViewTests
{
    private static string Row(string path) => "entry:" + path;

    private static JsonElement Columns(AppState state) => state.Feature("column-view");

    private static List<string> Folders(AppState state) =>
        Columns(state).GetProperty("columns").EnumerateArray().Select(c => Path.GetFileName(c.GetProperty("folder").GetString()!.TrimEnd('\\'))).ToList();

    private static JsonElement Column(AppState state, int depth) => Columns(state).GetProperty("columns").EnumerateArray().ElementAt(depth);

    private static List<string> Selected(AppState state, int depth) =>
        Column(state, depth).GetProperty("selected").EnumerateArray().Select(e => e.GetString()!).ToList();

    private static async Task Columns3(SuperExplorerApp app) =>
        await app.WaitUntilStateAsync("columns shown", s => s.Pane.ViewMode == "column" && Columns(s).GetProperty("shown").GetBoolean());

    private static byte[] Png()
    {
        // 1x1 white PNG
        return Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==");
    }

    private static Fixture Make()
    {
        var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Alpha/Inner/deep.txt"] = "deep",
            ["Alpha/Inner/other.txt"] = "other",
            ["Alpha/note.txt"] = "hello",
            ["Beta/b.txt"] = "b",
            ["Target/placeholder.txt"] = "t",
            ["readme.md"] = "# hi",
        });
        fixture.Write("Alpha/pic.png", Png());
        return fixture;
    }

    [Fact]
    public async Task ArrowsWalkTheColumnsAndAFilePreviews()
    {
        using var fixture = Make();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("Alpha")));
            Assert.True(await app.CommandAsync("view.as-columns"));
            await Columns3(app);
            var menu = await app.MenuAsync(["View", "Columns"], perform: false);
            Assert.True(menu.Checked);
            Assert.True(Columns(await app.StateAsync()).GetProperty("hidesPreviewPane").GetBoolean());

            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync(Row(fixture.At("Alpha")));
                await app.WaitUntilStateAsync("Alpha open", s => Folders(s).SequenceEqual([Path.GetFileName(fixture.Path), "Alpha"]) && s.Pane.Path == fixture.Path);
                await app.KeyAsync("right");
                await app.WaitUntilStateAsync("in Alpha", s => s.Pane.Path == fixture.At("Alpha") && s.Pane.SelectedNames.Count == 1);
                // Inner is the first folder in Alpha
                var inAlpha = await app.StateAsync();
                Assert.Equal(["Inner"], Selected(inAlpha, 1));
                await app.WaitUntilStateAsync("Inner's column", s => Folders(s).Count == 3);
                await app.KeyAsync("right");
                await app.WaitUntilStateAsync("in Inner", s => s.Pane.Path == fixture.At("Alpha\\Inner") && s.Pane.SelectedNames.SequenceEqual(["deep.txt"]));
                // a file: a preview column instead of another folder column
                var inInner = await app.WaitUntilStateAsync("preview", s => Columns(s).GetProperty("preview").ValueKind == JsonValueKind.Object);
                Assert.Equal("deep.txt", Columns(inInner).GetProperty("preview").GetProperty("name").GetString());
                Assert.Equal(3, Folders(inInner).Count);
                app.Screenshot("w_38-column-view");
                await app.KeyAsync("left");
                await app.WaitUntilStateAsync("back in Alpha", s => s.Pane.Path == fixture.At("Alpha") && s.Pane.SelectedNames.SequenceEqual(["Inner"]));
                await app.KeyAsync("down");
                await app.WaitUntilStateAsync("note.txt", s => s.Pane.SelectedNames.Count == 1 && s.Pane.SelectedNames[0] != "Inner");
            });
            var state = await app.StateAsync();
            Assert.Equal(2, Folders(state).Count);
        });
    }

    [Fact]
    public async Task AFilePreviewsAPictureAndADiskChangeReloadsOnlyItsColumn()
    {
        using var fixture = Make();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("Alpha")));
            Assert.True(await app.CommandAsync("view.as-columns"));
            await Columns3(app);
            await app.SelectAsync(Row(fixture.At("Alpha")));
            await app.WaitForElementAsync(Row(fixture.At("Alpha\\pic.png")));
            await app.SelectAsync(Row(fixture.At("Alpha\\pic.png")));
            var s = await app.WaitUntilStateAsync("picture preview", s => Columns(s).GetProperty("preview").ValueKind == JsonValueKind.Object);
            Assert.Equal("pic.png", Columns(s).GetProperty("preview").GetProperty("name").GetString());
            await app.WaitUntilStateAsync("thumbnail", s => Columns(s).GetProperty("preview").GetProperty("hasPicture").GetBoolean());

            // the first column belongs to the root, the second to the pane: a change in the root reloads the first alone
            var before = await app.StateAsync();
            int Reloads(AppState state, int depth) => Column(state, depth).GetProperty("reloads").GetInt32();
            var first = Reloads(before, 0);
            var second = Reloads(before, 1);
            fixture.Write("made outside.txt", "new");
            await app.WaitUntilStateAsync("the first column reloaded", s =>
                Column(s, 0).GetProperty("names").EnumerateArray().Any(n => n.GetString() == "made outside.txt"));
            var after = await app.StateAsync();
            Assert.True(Reloads(after, 0) > first);
            Assert.Equal(second, Reloads(after, 1));
        });
    }

    [Fact]
    public async Task ColumnWidthsAreDraggedAndRemembered()
    {
        using var fixture = Make();
        using var userData = Fixture.Make(prefix: "se-userdata");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("Alpha")));
            Assert.True(await app.CommandAsync("view.as-columns"));
            await Columns3(app);
            await app.SelectAsync(Row(fixture.At("Alpha")));
            await app.WaitUntilStateAsync("two columns", s => Folders(s).Count == 2);
            await app.WaitForElementAsync("column-divider:0");
            app.SetRange("column-divider:0", 333);
            var s = await app.WaitUntilStateAsync("saved", s => Columns(s).GetProperty("savedWidths").EnumerateArray().Any(w => Math.Abs(w.GetDouble() - 333) < 1));
            Assert.Equal(333, Column(s, 0).GetProperty("width").GetDouble(), 1);
        }, userData: userData.Path);

        File.Delete(userData.At("settings/session.json"));
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("Alpha")));
            Assert.True(await app.CommandAsync("view.as-columns"));
            await Columns3(app);
            var s = await app.WaitUntilStateAsync("width back", s => Columns(s).GetProperty("columns").GetArrayLength() > 0);
            Assert.Equal(333, Column(s, 0).GetProperty("width").GetDouble(), 1);
        }, userData: userData.Path);
    }

    [Fact]
    public async Task RenameTypeSelectAndDropWorkInAColumn()
    {
        using var fixture = Make();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("Alpha")));
            Assert.True(await app.CommandAsync("view.as-columns"));
            await Columns3(app);

            await app.WithInputAsync(async () =>
            {
                // type to select in the focused column
                await app.ClickAsync(Row(fixture.At("Alpha")));
                await app.WaitUntilStateAsync("Alpha", s => s.Pane.SelectedNames.SequenceEqual(["Alpha"]));
                await app.TypeAsync("tar");
                await app.WaitUntilStateAsync("Target", s => s.Pane.SelectedNames.SequenceEqual(["Target"]));
                await app.WaitUntilStateAsync("its column", s => Folders(s).Count == 2 && Folders(s)[1] == "Target");

                // rename a file of the second column in place
                await app.ClickAsync(Row(fixture.At("Target\\placeholder.txt")));
                await app.WaitUntilStateAsync("file", s => s.Pane.SelectedNames.SequenceEqual(["placeholder.txt"]));
                await app.KeyAsync("f2");
                await app.WaitForElementAsync("rename.box");
                app.SetText("rename.box", "renamed.txt");
                app.PostKey("enter");
            });
            await app.WaitUntilAsync("renamed on disk", _ => File.Exists(fixture.At("Target\\renamed.txt")) && !File.Exists(fixture.At("Target\\placeholder.txt")));
            await app.WaitUntilStateAsync("shown in its column", s =>
                Column(s, 1).GetProperty("names").EnumerateArray().Any(n => n.GetString() == "renamed.txt"));

            // drop a file from outside onto a folder of the first column
            var outside = Path.Combine(fixture.Path, "readme.md");
            await app.SendAsync("dragdrop.e2e-drop", new Dictionary<string, object?>
            {
                ["paths"] = new[] { outside },
                ["target"] = Row(fixture.At("Beta")),
                ["keys"] = Array.Empty<string>(),
                ["phase"] = "drop",
            });
            await app.WaitUntilAsync("moved into Beta", _ => File.Exists(fixture.At("Beta\\readme.md")) && !File.Exists(outside));
        });
    }

    [Fact]
    public async Task AFolderThatVanishesStepsTheColumnsBack()
    {
        using var fixture = Make();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("Alpha")));
            Assert.True(await app.CommandAsync("view.as-columns"));
            await Columns3(app);
            await app.SelectAsync(Row(fixture.At("Alpha")));
            await app.WaitForElementAsync(Row(fixture.At("Alpha\\Inner")));
            await app.SelectAsync(Row(fixture.At("Alpha\\Inner")));
            await app.WaitUntilStateAsync("three columns", s => Folders(s).Count == 3);
            Directory.Delete(fixture.At("Alpha\\Inner"), true);
            await app.WaitUntilStateAsync("stepped back", s => s.Pane.Path == fixture.At("Alpha") && Folders(s).Count == 2, TimeSpan.FromSeconds(20));
        });
    }
}
