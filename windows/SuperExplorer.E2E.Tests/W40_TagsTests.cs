using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_40 · Colour tags: added from the right-click menu and the File menu and the Tags… editor, drawn as dots beside names (details list
/// and icon view) and in the Tags column, listed in the sidebar and as "Files tagged X", kept through rename / move / copy, taken back by
/// Ctrl+Z, and refused in words on a drive that cannot keep them. Fixtures only; tags are real NTFS streams on the fixture's files.
/// </summary>
public class W40_TagsTests
{
    private static string Row(string path) => "entry:" + path;
    private static JsonElement Tags(AppState state) => state.Feature("tags");
    private static JsonElement List(AppState state) => state.Feature("search").GetProperty("list");
    private static string Stream(string path) => path + ":SuperExplorer.Tags";

    private static string? Written(string path)
    {
        try { return File.ReadAllText(Stream(path)); }
        catch (IOException) { return null; }
    }

    private static async Task Select(SuperExplorerApp app, params string[] paths)
    {
        await app.WaitForElementAsync(Row(paths[0]));
        await app.SelectAsync(Row(paths[0]));
        foreach (var path in paths.Skip(1)) app.AddToSelection(Row(path));
        var names = paths.Select(p => Path.GetFileName(p)).Order().ToList();
        await app.WaitUntilStateAsync("selected " + string.Join(", ", names), s => s.Pane.SelectedNames.Order().SequenceEqual(names));
    }

    private static async Task Run(SuperExplorerApp app, string command) => Assert.True(await app.CommandAsync(command), command + " did not run");

    private static Task Writes(SuperExplorerApp app, int count) =>
        app.WaitUntilStateAsync($"{count} files written", s => Tags(s).GetProperty("store").GetProperty("writes").GetInt32() >= count);

    private static JsonElement? RowOf(AppState state, string name) =>
        List(state).GetProperty("rows").EnumerateArray().Cast<JsonElement?>().FirstOrDefault(r => r!.Value.GetProperty("name").GetString() == name);

    private static List<string> Dots(AppState state, string name) =>
        RowOf(state, name) is { } row && row.GetProperty("dots").ValueKind == JsonValueKind.Array
            ? row.GetProperty("dots").EnumerateArray().Select(d => d.GetString()!).ToList() : [];

    private static Task Titles(SuperExplorerApp app, string? undo, string? redo) =>
        app.WaitUntilStateAsync($"undo titles {undo} / {redo}", s =>
        {
            var u = s.Feature("undo");
            return !u.GetProperty("busy").GetBoolean()
                && (undo == null || u.GetProperty("undoTitle").GetString() == undo)
                && (redo == null || u.GetProperty("redoTitle").GetString() == redo);
        });

    [Fact]
    public async Task ATagIsAddedShownListedFollowedAndUndone()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Work/report.txt"] = "r", ["Work/notes.txt"] = "n", ["Work/plain.txt"] = "p", ["Work/Sub/inner.txt"] = "i", ["Work/Docs"] = Fixture.Dir,
        });
        var work = fixture.At("Work");
        var report = fixture.At("Work/report.txt");
        var notes = fixture.At("Work/notes.txt");
        await SuperExplorerApp.WithAppAsync(work, async app =>
        {
            // Red on a file, through the File menu's Tags submenu
            await Select(app, report);
            Assert.True((await app.MenuAsync(["File", "Tags", "Red"], perform: false)).Enabled);
            Assert.False((await app.MenuAsync(["File", "Tags", "Red"], perform: false)).Checked);
            Assert.True((await app.MenuAsync(["File", "Tags", "Red"])).Performed);
            await Writes(app, 1);
            await app.WaitUntilStateAsync("a red dot", s => Dots(s, "report.txt").SequenceEqual(["red"]));
            Assert.Equal("6\tRed", Written(report)); // the real NTFS stream; the file's content is untouched
            Assert.Equal("r", File.ReadAllText(report));
            Assert.True((await app.MenuAsync(["File", "Tags", "Red"], perform: false)).Checked);
            await Titles(app, "Undo Add tag “Red”", null);

            // Orange and Blue on the other file, so a row can wear three; the Tags column says them in words
            await Select(app, notes);
            await Run(app, "tags.toggle.orange");
            await Writes(app, 2);
            await Run(app, "tags.toggle.blue");
            await Writes(app, 3);
            await Select(app, report);
            await Run(app, "tags.toggle.blue");
            await Writes(app, 4);
            await Run(app, "list.column.tags");
            await app.WaitUntilStateAsync("the Tags column", s => List(s).GetProperty("order").EnumerateArray().Any(c => c.GetString() == "tags"));
            var state = await app.WaitUntilStateAsync("both rows tagged", s =>
                Dots(s, "notes.txt").SequenceEqual(["orange", "blue"]) && Dots(s, "report.txt").SequenceEqual(["red", "blue"]));
            Assert.Equal("Red, Blue", RowOf(state, "report.txt")!.Value.GetProperty("tags").GetString());
            Assert.Equal("Orange, Blue", RowOf(state, "notes.txt")!.Value.GetProperty("tags").GetString());
            Assert.Empty(Dots(state, "plain.txt"));
            app.Screenshot("w_40-dots-and-tags-column");

            // the sidebar lists the tags; Red shows the files that wear it, in a list that says so
            await app.WaitUntilStateAsync("the sidebar names Red", s => Tags(s).GetProperty("sidebar").EnumerateArray()
                .Any(r => r.GetProperty("name").GetString() == "Red"));
            Assert.Equal(["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"],
                Tags(state).GetProperty("sidebar").EnumerateArray().Select(r => r.GetProperty("name").GetString()!).Take(7));
            await app.SelectAsync("sidebar:tag:Red");
            state = await app.WaitUntilStateAsync("Files tagged Red", s => Tags(s).GetProperty("pane").GetProperty("tag").GetString() == "Red"
                && !Tags(s).GetProperty("pane").GetProperty("loading").GetBoolean());
            Assert.Equal("Files tagged “Red” · 1 item", Tags(state).GetProperty("pane").GetProperty("banner").GetString());
            await app.WaitUntilStateAsync("the list shows report.txt only", s => s.Pane.VisibleNames!.SequenceEqual(["report.txt"]));
            app.Screenshot("w_40-files-tagged");
            await Run(app, "tags.close");
            await app.WaitUntilStateAsync("the folder is back", s => Tags(s).GetProperty("pane").GetProperty("tag").ValueKind == JsonValueKind.Null
                && s.Pane.VisibleNames!.Contains("plain.txt"));
            await app.WaitUntilStateAsync("dots are back", s => Dots(s, "report.txt").Count == 2);

            // Back closes a list too, before it touches the history
            await app.SelectAsync("sidebar:tag:Blue");
            await app.WaitUntilStateAsync("Files tagged Blue", s => Tags(s).GetProperty("pane").GetProperty("tag").GetString() == "Blue"
                && s.Pane.VisibleNames!.Order().SequenceEqual(["notes.txt", "report.txt"]));
            await Run(app, "go.back");
            await app.WaitUntilStateAsync("closed by Back", s => Tags(s).GetProperty("pane").GetProperty("tag").ValueKind == JsonValueKind.Null
                && s.Pane.Path == work);

            // the tag follows a rename, a move into a folder and a copy
            await Select(app, report);
            await Run(app, "file.rename");
            await app.WaitUntilStateAsync("naming", s => s.Feature("fileops").GetProperty("rename").ValueKind == JsonValueKind.Object);
            app.SetText("rename.box", "report-final.txt");
            app.PostKey("enter");
            var renamed = fixture.At("Work/report-final.txt");
            await app.WaitForElementAsync(Row(renamed));
            await app.WaitUntilStateAsync("the renamed file still wears its dots", s => Dots(s, "report-final.txt").SequenceEqual(["red", "blue"]));
            Assert.Equal("6\tRed\n4\tBlue", Written(renamed));

            await Select(app, renamed);
            await Run(app, "edit.copy");
            await Run(app, "edit.paste");
            var copy = fixture.At("Work/report-final - Copy.txt");
            await app.WaitForElementAsync(Row(copy));
            await app.WaitUntilAsync("the copy holds the stream", _ => Written(copy) != null);
            await app.WaitUntilStateAsync("the copy wears the tags too", s => Dots(s, "report-final - Copy.txt").SequenceEqual(["red", "blue"]));
            Assert.Equal("6\tRed\n4\tBlue", Written(copy));

            await Select(app, renamed);
            await Run(app, "edit.cut");
            await app.DoubleClickAsync(Row(fixture.At("Work/Sub")));
            await app.WaitUntilStateAsync("in Sub", s => s.Pane.Path == fixture.At("Work/Sub"));
            await Run(app, "edit.paste");
            var moved = fixture.At("Work/Sub/report-final.txt");
            await app.WaitForElementAsync(Row(moved));
            await app.WaitUntilStateAsync("the moved file wears its dots", s => Dots(s, "report-final.txt").SequenceEqual(["red", "blue"]));
            await app.SelectAsync("sidebar:tag:Red");
            await app.WaitUntilStateAsync("the list finds both places", s => Tags(s).GetProperty("pane").GetProperty("count").GetInt32() == 2
                && s.Pane.VisibleNames!.Order().SequenceEqual(["report-final - Copy.txt", "report-final.txt"]));
            await Run(app, "tags.close");
            await app.WaitUntilStateAsync("in Sub again", s => s.Pane.Path == fixture.At("Work/Sub"));

            // Ctrl+Z takes a tag edit back (and it is the newest step again after the file operations are undone)
            await Select(app, moved);
            await Run(app, "tags.clear");
            await app.WaitUntilStateAsync("no dots", s => Dots(s, "report-final.txt").Count == 0);
            Assert.Null(Written(moved));
            await Titles(app, "Undo Remove all tags", null);
            await app.WithInputAsync(() => app.KeyAsync("ctrl+z"));
            await Titles(app, null, "Redo Remove all tags");
            await app.WaitUntilStateAsync("the dots are back", s => Dots(s, "report-final.txt").SequenceEqual(["red", "blue"]));
            Assert.Equal("6\tRed\n4\tBlue", Written(moved));
            await app.WithInputAsync(() => app.KeyAsync("ctrl+y"));
            await app.WaitUntilStateAsync("redone", s => Dots(s, "report-final.txt").Count == 0);
            Assert.Null(Written(moved));
            await app.WithInputAsync(() => app.KeyAsync("ctrl+z"));
            await app.WaitUntilStateAsync("undone again", s => Dots(s, "report-final.txt").Count == 2);
            Assert.True(Tags(await app.StateAsync()).GetProperty("store").GetProperty("undoRestores").GetInt32() >= 2);
        });
    }

    [Fact]
    public async Task TheEditorAddsANamedTagAndTheRightClickMenuHasTheTagsLine()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "a", ["b.txt"] = "b" });
        var a = fixture.At("a.txt");
        var b = fixture.At("b.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, a, b);
            await app.SendAsync("contextmenu.build");
            var menu = (await app.StateAsync()).Feature("contextmenu").GetProperty("items").EnumerateArray().ToList();
            var tags = menu.Single(i => i.GetProperty("id").GetString() == "tags");
            Assert.Equal(["tags.toggle.red", "tags.toggle.orange", "tags.toggle.yellow", "tags.toggle.green", "tags.toggle.blue",
                "tags.toggle.purple", "tags.toggle.gray", "tags.edit", "tags.clear"],
                tags.GetProperty("children").EnumerateArray().Select(c => c.GetProperty("id").GetString()!));
            await app.SendAsync("contextmenu.choose", new Dictionary<string, object?> { ["line"] = "tags.toggle.green" });
            await Writes(app, 2);
            await app.WaitUntilStateAsync("both green", s => Dots(s, "a.txt").SequenceEqual(["green"]) && Dots(s, "b.txt").SequenceEqual(["green"]));

            // the editor: a name typed and Enter adds a tag (without a colour: it is a plain name), a click on a row toggles
            await Run(app, "tags.edit");
            await app.WaitForElementAsync("tags.editor.field");
            var state = await app.WaitUntilStateAsync("the editor", s => Tags(s).GetProperty("editor").GetProperty("open").GetBoolean());
            Assert.Equal("Tags for 2 items", Tags(state).GetProperty("editor").GetProperty("title").GetString());
            var green = Tags(state).GetProperty("editor").GetProperty("rows").EnumerateArray().Single(r => r.GetProperty("name").GetString() == "Green");
            Assert.Equal("all", green.GetProperty("state").GetString());
            app.SetText("tags.editor.field", "Urgent Clients");
            await app.WithInputAsync(() => app.KeyAsync("enter"));
            await Writes(app, 4);
            state = await app.WaitUntilStateAsync("the row for the new tag", s => Tags(s).GetProperty("editor").GetProperty("rows")
                .EnumerateArray().Any(r => r.GetProperty("name").GetString() == "Urgent Clients" && r.GetProperty("state").GetString() == "all"));
            app.Screenshot("w_40-tags-editor");
            await app.InvokeAsync("tags.editor.row:Green"); // takes Green off both
            await Writes(app, 6);
            await app.WaitUntilStateAsync("no dots, two tags", s => Dots(s, "a.txt").Count == 0
                && Tags(s).GetProperty("editor").GetProperty("rows").EnumerateArray().Any(r => r.GetProperty("name").GetString() == "Green" && r.GetProperty("state").GetString() == "none"));
            Assert.Equal("0\tUrgent Clients", Written(a));
            await app.PressInDialogAsync("Done");
            await app.WaitUntilStateAsync("the editor is closed", s => !Tags(s).GetProperty("editor").GetProperty("open").GetBoolean());

            // the sidebar lists the named tag; its files are a click away
            await app.WaitForElementAsync("sidebar:tag:Urgent Clients");
            await app.SelectAsync("sidebar:tag:Urgent Clients");
            await app.WaitUntilStateAsync("two files tagged", s => Tags(s).GetProperty("pane").GetProperty("count").GetInt32() == 2);
        });
    }

    [Fact]
    public async Task ADriveThatCannotKeepTagsSaysSoInWords()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "a" });
        var a = fixture.At("a.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            // a stand-in for an exFAT stick (a test cannot format one): the app treats this folder's drive as one that keeps no streams
            await app.SendAsync("tags.test.refuse-drive", new Dictionary<string, object?> { ["prefix"] = fixture.Path });
            await Select(app, a);
            await Run(app, "tags.toggle.red");
            await app.PressInDialogAsync("OK");
            var state = await app.WaitUntilStateAsync("told", s => Tags(s).GetProperty("store").GetProperty("told").GetArrayLength() == 1);
            var told = Tags(state).GetProperty("store").GetProperty("told")[0].GetString()!;
            Assert.Contains("The tags of “a.txt” can’t be changed.", told);
            Assert.Contains("can’t keep tags", told);
            Assert.Contains("NTFS or ReFS", told);
            Assert.Equal("unsupporteddrive", Tags(state).GetProperty("store").GetProperty("failures")[0].GetProperty("kind").GetString());
            Assert.Null(Written(a));
            Assert.Empty(Dots(state, "a.txt"));
            Assert.False((await app.StateAsync()).Feature("undo").GetProperty("canUndo").GetBoolean());
        });
    }

    [Fact]
    public async Task TheIconViewDrawsTheDotsInFrontOfTheSize()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "aaaa", ["b.txt"] = "b", ["c.txt"] = "c" });
        var a = fixture.At("a.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Select(app, a);
            await Run(app, "tags.toggle.purple");
            await Run(app, "tags.toggle.green");
            await Writes(app, 2);
            await Run(app, "view.as-icons");
            await app.WaitUntilStateAsync("icons", s => s.Pane.ViewMode == "icon");
            var state = await app.WaitUntilStateAsync("dots under the icon", s => s.Feature("icon-view").GetProperty("tiles").EnumerateArray()
                .Any(t => t.GetProperty("name").GetString() == "a.txt" && t.GetProperty("dots").ValueKind == JsonValueKind.Array
                    && t.GetProperty("dots").EnumerateArray().Select(d => d.GetString()).SequenceEqual(["purple", "green"])));
            var tiles = state.Feature("icon-view").GetProperty("tiles").EnumerateArray().ToList();
            Assert.NotEmpty(tiles.Single(t => t.GetProperty("name").GetString() == "a.txt").GetProperty("info").GetString()!); // the size is still there
            Assert.All(tiles.Where(t => t.GetProperty("name").GetString() != "a.txt"),
                t => Assert.True(t.GetProperty("dots").ValueKind is JsonValueKind.Null || t.GetProperty("dots").GetArrayLength() == 0));
            app.Screenshot("w_40-icon-view-dots");
        });
    }
}
