using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_24 · Groups of folders. Fixture folders only; nothing is ever moved by a group.</summary>
public class W24_GroupsTests
{
    private static Fixture Tree() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Alpha/a.txt"] = "a", ["Beta/b.txt"] = "b", ["Gamma/g.txt"] = "g", ["Delta"] = Fixture.Dir, ["notes.txt"] = "n",
    });

    private static JsonElement Groups(AppState state) => state.Feature("groups").GetProperty("groups");

    private static string[] Paths(JsonElement group) =>
        group.GetProperty("folders").EnumerateArray().Select(f => f.GetProperty("path").GetString()!).ToArray();

    private static async Task SelectAsync(SuperExplorerApp app, params string[] paths)
    {
        await app.SelectAsync("entry:" + paths[0]);
        foreach (var path in paths.Skip(1)) app.AddToSelection("entry:" + path);
        await app.WaitUntilStateAsync("selected", s => s.Pane.SelectionCount == paths.Length);
    }

    [Fact]
    public async Task ANewGroupHidesItsFoldersAndTheStripOpensItsFlyout()
    {
        using var fixture = Tree();
        string alpha = fixture.At("Alpha"), beta = fixture.At("Beta");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await SelectAsync(app, alpha, beta);
            var menu = await app.MenuAsync(["File", "New group with selection"]);
            Assert.True(menu.Performed);
            Assert.Equal("Ctrl+Alt+G", menu.Key);

            await app.WaitUntilStateAsync("the group is made and its folders left the list", s =>
                s.Features.ContainsKey("groups") && Groups(s).GetArrayLength() == 1
                && s.Pane.VisibleNames!.OrderBy(n => n).SequenceEqual(["Delta", "Gamma", "notes.txt"]));
            var state = await app.StateAsync();
            Assert.Equal("blue", Groups(state)[0].GetProperty("color").GetString());
            Assert.Equal("New group", Groups(state)[0].GetProperty("name").GetString());
            Assert.Equal(["Alpha", "Beta"], Paths(Groups(state)[0]).Select(Path.GetFileName).Order().ToArray());
            Assert.Empty(state.Pane.Selection ?? []);

            // one tile above the list, and the status bar counts the groups
            await app.WaitUntilAsync("the strip and its tile", els => els.WithId("groups.strip") != null
                && els.IdsWithPrefix("groups.tile:").Count == 1 && els.Text("status.item-count") == "3 items, 1 group");
            Assert.Equal("Groups in " + Path.GetFileName(fixture.Path), app.Elements().Text("groups.strip-title"));
            Assert.True(app.Elements().WithId("groups.strip")!.Bounds.Y < app.Elements().WithId("entry:" + fixture.At("Gamma"))!.Bounds.Y);

            // the flyout opened with the name ready to type
            await app.WaitForElementAsync("groups.name-field");
            app.SetText("groups.name-field", "Work");
            await app.KeyAsync("enter");
            await app.WaitUntilStateAsync("renamed", s => Groups(s)[0].GetProperty("name").GetString() == "Work");
            await app.WaitUntilAsync("the subtitle", els => els.Text("groups.subtitle")!.StartsWith("2 folders"));

            // recolour with a click on a swatch
            await app.ClickAsync("groups.color:red");
            await app.WaitUntilStateAsync("red", s => Groups(s)[0].GetProperty("color").GetString() == "red");
            app.Screenshot("w_24-groups");

            // a folder out of the group is listed again; a folder in is hidden
            await app.ClickAsync("groups.remove:" + beta);
            await app.WaitUntilStateAsync("Beta is back", s => s.Pane.VisibleNames!.Contains("Beta") && !s.Pane.VisibleNames!.Contains("Alpha"));

            // ungroup: everything is listed again, no strip
            await app.InvokeAsync("groups.ungroup");
            await app.WaitUntilStateAsync("no group", s => Groups(s).GetArrayLength() == 0 && s.Pane.VisibleNames!.Contains("Alpha"));
            await app.WaitUntilAsync("no strip, no groups in the count", els =>
                els.IdsWithPrefix("groups.tile:").Count == 0 && els.Text("status.item-count") == "5 items");
            Assert.True(Directory.Exists(alpha) && Directory.Exists(beta)); // never anything on disk
        });
    }

    [Fact]
    public async Task AnOpenGroupShowsItsFoldersFourToARowAndASearchNarrowsThem()
    {
        var names = new[] { "Apples", "Bananas", "Cherries", "Dates", "Elderberries", "Figs" };
        using var fixture = Fixture.Make(names.ToDictionary(n => n + "/x.txt", n => (Fixture.Item)"x"));
        var paths = names.Select(fixture.At).ToArray();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await SelectAsync(app, paths);
            await app.CommandAsync("groups.new");
            await app.WaitUntilStateAsync("the group", s => s.Features.ContainsKey("groups") && Groups(s).GetArrayLength() == 1);
            await app.WaitForElementAsync("groups.search");

            // four to a row: the first four share a line, the fifth starts the next
            var els = await app.WaitUntilAsync("six folder tiles", e => e.IdsWithPrefix("groups.folder:").Count == 6);
            double Y(string name) => els.WithId("groups.folder:" + fixture.At(name))!.Bounds.Y;
            double X(string name) => els.WithId("groups.folder:" + fixture.At(name))!.Bounds.X;
            Assert.Equal(Y("Apples"), Y("Dates"), 1);
            Assert.True(Y("Elderberries") > Y("Apples") + 40);
            Assert.True(X("Apples") < X("Bananas") && X("Bananas") < X("Cherries") && X("Cherries") < X("Dates"));
            Assert.Equal(X("Apples"), X("Elderberries"), 1);
            // a click on the tile opens it right under that tile
            await app.KeyAsync("escape"); // the name being typed
            await app.KeyAsync("escape");
            await app.WaitUntilAsync("closed", e => e.WithId("groups.search") == null);
            var tileId = app.Elements().IdsWithPrefix("groups.tile:").Single();
            await app.InvokeAsync(tileId);
            els = await app.WaitUntilAsync("open again", e => e.WithId("groups.search") != null);
            var tile = els.WithId(tileId)!.Bounds;
            var search0 = els.WithId("groups.search")!.Bounds;
            Assert.True(search0.Y > tile.Y + tile.Height - 4, "the flyout opens below its tile");
            await Task.Delay(500); // the flyout's own opening animation, for the picture only
            app.Screenshot("w_24-groups-grid");

            // the search narrows the grid; nothing matching says so
            app.SetText("groups.search", "ber");
            await app.WaitUntilAsync("only the berries", e => e.IdsWithPrefix("groups.folder:").Count == 1 && e.WithId("groups.folder:" + fixture.At("Elderberries")) != null);
            app.SetText("groups.search", "zzz");
            await app.WaitUntilAsync("no match", e => e.IdsWithPrefix("groups.folder:").Count == 0 && e.WithId("groups.no-match") != null);
            app.SetText("groups.search", "");
            await app.WaitUntilAsync("all again", e => e.IdsWithPrefix("groups.folder:").Count == 6);
        });
    }

    [Fact]
    public async Task AFolderLivesInOneGroupAndTheSidebarAndAddFolderWork()
    {
        using var fixture = Tree();
        using var userData = Fixture.Make(prefix: "se-userdata");
        string alpha = fixture.At("Alpha"), beta = fixture.At("Beta"), gamma = fixture.At("Gamma");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await SelectAsync(app, alpha);
            await app.CommandAsync("groups.new");
            await app.WaitUntilStateAsync("first group", s => s.Features.ContainsKey("groups") && Groups(s).GetArrayLength() == 1);
            await app.KeyAsync("escape");
            await SelectAsync(app, beta);
            await app.CommandAsync("groups.new");
            await app.WaitUntilStateAsync("second group", s => Groups(s).GetArrayLength() == 2);
            await app.KeyAsync("escape");
            var state = await app.StateAsync();
            Assert.Equal("New group", Groups(state)[0].GetProperty("name").GetString());
            Assert.Equal("New group 2", Groups(state)[1].GetProperty("name").GetString());
            Assert.Equal(["blue", "orange"], Groups(state).EnumerateArray().Select(g => g.GetProperty("color").GetString()).ToArray());
            var first = Groups(state)[0].GetProperty("id").GetString()!;
            var second = Groups(state)[1].GetProperty("id").GetString()!;

            // the sidebar lists them; a click goes to the folder and opens the group
            await app.WaitUntilAsync("the sidebar rows", els => els.WithId("sidebar:group:" + first) != null && els.WithId("sidebar:group:" + second) != null);
            await app.InvokeAsync("groups.tile:" + first);
            await app.WaitForElementAsync("groups.add-folder");

            // Add folder takes Beta out of the other group: a folder lives in one group
            File.WriteAllText(Path.Combine(app.UserData, "e2e-groups-pick.json"), JsonSerializer.Serialize(new { path = beta }));
            await app.InvokeAsync("groups.add-folder");
            await app.WaitUntilStateAsync("Beta moved", s => Groups(s).EnumerateArray().Single(g => g.GetProperty("id").GetString() == first).GetProperty("folders").GetArrayLength() == 2
                && Groups(s).EnumerateArray().Single(g => g.GetProperty("id").GetString() == second).GetProperty("folders").GetArrayLength() == 0);

            // show in sidebar off: the row goes
            await app.ClickAsync("groups.show-in-sidebar");
            await app.WaitUntilAsync("the row is gone", els => els.WithId("sidebar:group:" + first) == null);
            Assert.False(Groups(await app.StateAsync())[0].GetProperty("showInSidebar").GetBoolean());
        }, userData: userData.Path);
    }

    [Fact]
    public async Task GroupsFollowRenamedMovedAndDeletedFoldersAndNeverAStranger()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Sub/Alpha/a.txt"] = "a", ["Sub/Beta/b.txt"] = "b", ["Sub/Gamma/g.txt"] = "g", ["Sub/notes.txt"] = "n",
        });
        string sub = fixture.At("Sub"), alpha = fixture.At("Sub/Alpha"), beta = fixture.At("Sub/Beta"), gamma = fixture.At("Sub/Gamma");
        await SuperExplorerApp.WithAppAsync(sub, async app =>
        {
            await SelectAsync(app, alpha, beta, gamma);
            await app.CommandAsync("groups.new");
            await app.WaitUntilStateAsync("ids made in the background", s => s.Features.ContainsKey("groups") && Groups(s).GetArrayLength() == 1
                && Groups(s)[0].GetProperty("folders").EnumerateArray().All(f => f.GetProperty("id").ValueKind == JsonValueKind.String));
            await app.KeyAsync("escape");

            // renamed behind the app's back, and another folder takes the old name
            Directory.Move(alpha, fixture.At("Sub/Zeta"));
            Directory.CreateDirectory(alpha);
            await app.SendAsync("groups.test.look-up");
            await app.WaitUntilStateAsync("the group follows Zeta, not the stranger Alpha", s =>
                Paths(Groups(s)[0]).Contains(fixture.At("Sub/Zeta")) && !Paths(Groups(s)[0]).Contains(alpha)
                && s.Pane.VisibleNames!.Contains("Alpha") && !s.Pane.VisibleNames!.Contains("Zeta"));

            // deleted: it leaves the group
            Directory.Delete(beta, recursive: true);
            await app.SendAsync("groups.test.look-up");
            await app.WaitUntilStateAsync("Beta left", s => Paths(Groups(s)[0]).Length == 2 && !Paths(Groups(s)[0]).Contains(beta));

            // the folder the group lives in is renamed in the app: followed at once, through the file journal
            await app.CommandAsync("go.enclosing");
            await app.WaitUntilStateAsync("up", s => s.Pane.Path == fixture.Path);
            await app.SelectAsync("entry:" + sub);
            await app.KeyAsync("f2");
            await app.TypeAsync("Sub2");
            await app.KeyAsync("enter");
            await app.WaitUntilStateAsync("the group lives in Sub2", s => Groups(s)[0].GetProperty("parent").GetString() == fixture.At("Sub2")
                && Paths(Groups(s)[0]).Contains(fixture.At("Sub2/Zeta")) && Paths(Groups(s)[0]).Contains(fixture.At("Sub2/Gamma")));
        });
    }
}