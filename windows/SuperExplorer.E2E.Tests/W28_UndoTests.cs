using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_28 · Ctrl+Z / Ctrl+Y take back and redo every file operation; a moved folder is followed by panes, favourites, groups and the
/// Drop Stack. Fixtures only; the Recycle Bin is a folder of the test's (E2E mode).
/// </summary>
public class W28_UndoTests
{
    private static string Row(string path) => "entry:" + path;

    private static JsonElement Undo(AppState state) => state.Feature("undo");

    private static Task Captured(SuperExplorerApp app, int count) =>
        app.WaitUntilStateAsync($"{count} steps captured", s => Undo(s).GetProperty("captured").GetInt32() >= count
            && s.Feature("fileops").GetProperty("busy").GetInt32() == 0);

    private static Task Titles(SuperExplorerApp app, string? undo, string? redo) =>
        app.WaitUntilStateAsync($"titles {undo} / {redo}", s =>
            !Undo(s).GetProperty("busy").GetBoolean()
            && (undo == null || Undo(s).GetProperty("undoTitle").GetString() == undo)
            && (redo == null || Undo(s).GetProperty("redoTitle").GetString() == redo));

    private static async Task Run(SuperExplorerApp app, string command) => Assert.True(await app.CommandAsync(command), command + " did not run");

    private static async Task Select(SuperExplorerApp app, params string[] paths)
    {
        await app.WaitForElementAsync(Row(paths[0]));
        await app.SelectAsync(Row(paths[0]));
        foreach (var path in paths.Skip(1)) app.AddToSelection(Row(path));
        var names = paths.Select(p => Path.GetFileName(p)).Order().ToList();
        await app.WaitUntilStateAsync("selected " + string.Join(", ", names), s => s.Pane.SelectedNames.Order().SequenceEqual(names));
    }

    private static async Task Rename(SuperExplorerApp app, string path, string to)
    {
        await Select(app, path);
        await Run(app, "file.rename");
        await app.WaitUntilStateAsync("naming", s => s.Feature("fileops").GetProperty("rename").ValueKind == JsonValueKind.Object);
        app.SetText("rename.box", to);
        app.PostKey("enter");
    }

    [Fact]
    public async Task MoveCopyRenameNewAndDuplicateAreTakenBackAndDoneAgain()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["From/a.txt"] = "a", ["From/b.txt"] = "b", ["From/To"] = Fixture.Dir,
        });
        var from = fixture.At("From");
        await SuperExplorerApp.WithAppAsync(from, async app =>
        {
            Assert.False((await app.MenuAsync(["Edit", "Undo"], perform: false)).Enabled);

            // a move of two items: cut, paste into To
            await Select(app, fixture.At("From/a.txt"), fixture.At("From/b.txt"));
            await Run(app, "edit.cut");
            await app.SelectAsync(Row(fixture.At("From/To")));
            await Run(app, "file.open");
            await app.WaitUntilStateAsync("in To", s => s.Pane.Path == fixture.At("From/To"));
            await Run(app, "edit.paste");
            await Captured(app, 1);
            await Titles(app, "Undo Move of 2 items", null);
            Assert.True((await app.MenuAsync(["Edit", "Undo Move of 2 items"], perform: false)).Enabled);
            Assert.False(File.Exists(fixture.At("From/a.txt")));

            // Ctrl+Z with the keyboard in the list
            await app.WaitForElementAsync(Row(fixture.At("From/To/a.txt")));
            await Select(app, fixture.At("From/To/a.txt"));
            await app.WithInputAsync(() => app.KeyAsync("ctrl+z"));
            await Titles(app, null, "Redo Move of 2 items");
            Assert.Equal("a", File.ReadAllText(fixture.At("From/a.txt")));
            Assert.Equal("b", File.ReadAllText(fixture.At("From/b.txt")));
            Assert.False(File.Exists(fixture.At("From/To/a.txt")));
            app.Screenshot("w_28-undo-menu");

            // Ctrl+Y does it again; Ctrl+Shift+Z is the other redo key
            await app.WithInputAsync(() => app.KeyAsync("ctrl+y"));
            await Titles(app, "Undo Move of 2 items", null);
            Assert.True(File.Exists(fixture.At("From/To/b.txt")));
            await app.WithInputAsync(() => app.KeyAsync("ctrl+z"));
            await Titles(app, null, "Redo Move of 2 items");
            await app.WithInputAsync(() => app.KeyAsync("ctrl+shift+z"));
            await Titles(app, "Undo Move of 2 items", null);
            await app.WithInputAsync(() => app.KeyAsync("ctrl+z"));
            await Titles(app, null, "Redo Move of 2 items");
            Assert.True(File.Exists(fixture.At("From/a.txt")));

            // what an undo put back is selected where the pane shows it
            await Run(app, "go.enclosing");
            await app.WaitUntilStateAsync("in From", s => s.Pane.Path == from);
            await Run(app, "edit.redo");
            await Titles(app, "Undo Move of 2 items", null);
            await Run(app, "edit.undo");
            await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.Order().SequenceEqual(["a.txt", "b.txt"]));

            // a rename
            await Rename(app, fixture.At("From/a.txt"), "z.txt");
            await Captured(app, 2);
            await Titles(app, "Undo Rename", null);
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo Rename");
            Assert.True(File.Exists(fixture.At("From/a.txt")));
            Assert.False(File.Exists(fixture.At("From/z.txt")));
            await Run(app, "edit.redo");
            await Titles(app, "Undo Rename", null);
            Assert.True(File.Exists(fixture.At("From/z.txt")));
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo Rename");

            // a new folder, then a duplicate
            await Run(app, "file.new-folder");
            await app.WaitUntilStateAsync("named", s => s.Feature("fileops").GetProperty("rename").ValueKind == JsonValueKind.Object);
            app.PostKey("enter");
            await Captured(app, 3);
            await Titles(app, "Undo New folder", null);
            Assert.True(Directory.Exists(fixture.At("From/New folder")));
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo New folder");
            Assert.False(Directory.Exists(fixture.At("From/New folder")));
            await Run(app, "edit.redo");
            await Titles(app, "Undo New folder", null);
            Assert.True(Directory.Exists(fixture.At("From/New folder")));

            await Select(app, fixture.At("From/b.txt"));
            await Run(app, "file.duplicate");
            await Captured(app, 4);
            await Titles(app, "Undo Duplicate of “b.txt”", null);
            Assert.Equal("b", File.ReadAllText(fixture.At("From/b - Copy.txt")));
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo Duplicate of “b.txt”");
            Assert.False(File.Exists(fixture.At("From/b - Copy.txt")));
            Assert.True(File.Exists(fixture.At("From/b.txt")));
            await Run(app, "edit.redo");
            await Titles(app, "Undo Duplicate of “b.txt”", null);
            Assert.True(File.Exists(fixture.At("From/b - Copy.txt")));

            // a copy the user has changed since is left alone, and the sentence says why
            File.WriteAllText(fixture.At("From/b - Copy.txt"), "the user has edited this copy");
            await Run(app, "edit.undo");
            await app.WaitForElementAsync("dialog");
            Assert.Contains("has changed since it was made", Undo(await app.StateAsync()).GetProperty("told")[0].GetString());
            app.Screenshot("w_28-changed-since");
            await app.InvokeAsync("CloseButton");
            await app.WaitUntilAsync("the dialog to close", e => e.WithId("dialog") == null);
            Assert.Equal("the user has edited this copy", File.ReadAllText(fixture.At("From/b - Copy.txt")));
            // the stale step left the history; the one before it is next
            await Titles(app, "Undo New folder", null);
        });
    }

    [Fact]
    public async Task ACopyIsUndoneAndADeleteComesBackFromTheRecycleBin()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["From/a.txt"] = "a", ["From/Folder/inner.txt"] = "inner", ["To"] = Fixture.Dir,
        });
        await SuperExplorerApp.WithAppAsync(fixture.At("From"), async app =>
        {
            // copy to another folder
            await Select(app, fixture.At("From/a.txt"));
            await Run(app, "edit.copy");
            await app.WaitUntilStateAsync("copied", s => s.App.Clipboard is { Cut: false });
            await Run(app, "go.enclosing");
            await app.WaitUntilStateAsync("up", s => s.Pane.Path == fixture.Path);
            await app.WaitForElementAsync(Row(fixture.At("To")));
            await app.SelectAsync(Row(fixture.At("To")));
            await Run(app, "file.open");
            await app.WaitUntilStateAsync("in To", s => s.Pane.Path == fixture.At("To"));
            await Run(app, "edit.paste");
            await Captured(app, 1);
            await Titles(app, "Undo Copy of “a.txt”", null);
            Assert.True(File.Exists(fixture.At("To/a.txt")));
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo Copy of “a.txt”");
            Assert.False(File.Exists(fixture.At("To/a.txt")));
            Assert.Equal("a", File.ReadAllText(fixture.At("From/a.txt"))); // the original is never touched
            await Run(app, "edit.redo");
            await Titles(app, "Undo Copy of “a.txt”", null);
            Assert.Equal("a", File.ReadAllText(fixture.At("To/a.txt")));

            // delete a file and a folder, then bring them back
            await Run(app, "go.enclosing");
            await app.WaitUntilStateAsync("up", s => s.Pane.Path == fixture.Path);
            await app.WaitForElementAsync(Row(fixture.At("From")));
            await app.SelectAsync(Row(fixture.At("From")));
            await Run(app, "file.open");
            await app.WaitUntilStateAsync("in From", s => s.Pane.Path == fixture.At("From"));
            await Select(app, fixture.At("From/a.txt"), fixture.At("From/Folder"));
            await Run(app, "file.delete");
            await app.WaitUntilStateAsync("gone", s => !File.Exists(fixture.At("From/a.txt")) && !Directory.Exists(fixture.At("From/Folder")));
            await Captured(app, 2);
            await Titles(app, "Undo Delete of 2 items", null);
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo Delete of 2 items");
            Assert.Equal("a", File.ReadAllText(fixture.At("From/a.txt")));
            Assert.Equal("inner", File.ReadAllText(fixture.At("From/Folder/inner.txt")));
            await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.Order().SequenceEqual(["a.txt", "Folder"]));
            await Run(app, "edit.redo");
            await Titles(app, "Undo Delete of 2 items", null);
            Assert.False(File.Exists(fixture.At("From/a.txt")));
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo Delete of 2 items");
            Assert.True(File.Exists(fixture.At("From/a.txt")));

            // a name taken meanwhile refuses, says so, and overwrites nothing
            await Select(app, fixture.At("From/a.txt"));
            await Run(app, "file.delete");
            await Captured(app, 3);
            fixture.Write("From/a.txt", "a stranger");
            await Run(app, "edit.undo");
            await app.WaitForElementAsync("dialog");
            Assert.Contains("already an item named “a.txt”", Undo(await app.StateAsync()).GetProperty("told")[0].GetString());
            await app.InvokeAsync("CloseButton");
            await app.WaitUntilAsync("the dialog to close", e => e.WithId("dialog") == null);
            Assert.Equal("a stranger", File.ReadAllText(fixture.At("From/a.txt")));
            // the history is as it was: once the name is free the same Undo works
            await Titles(app, "Undo Delete", null);
            File.Delete(fixture.At("From/a.txt"));
            await Run(app, "edit.undo");
            await Titles(app, null, "Redo Delete");
            Assert.Equal("a", File.ReadAllText(fixture.At("From/a.txt")));
        });
    }

    [Fact]
    public async Task APermanentDeleteIsNotUndoableAndAnEditedTextBoxKeepsItsOwnCtrlZ()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "a", ["b.txt"] = "b" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await Rename(app, fixture.At("a.txt"), "c.txt");
            await Captured(app, 1);
            await Titles(app, "Undo Rename", null);

            // typing in the rename box: Ctrl+Z is the text's, the file history stays
            await Select(app, fixture.At("b.txt"));
            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("f2");
                await app.WaitUntilStateAsync("naming", s => s.Feature("fileops").GetProperty("rename").ValueKind == JsonValueKind.Object);
                await app.TypeAsync("q");
                await app.KeyAsync("ctrl+z");
                await app.KeyAsync("escape");
            });
            await app.WaitUntilStateAsync("not naming", s => s.Feature("fileops").GetProperty("rename").ValueKind != JsonValueKind.Object);
            Assert.True(File.Exists(fixture.At("c.txt")));
            Assert.Equal("Undo Rename", Undo(await app.StateAsync()).GetProperty("undoTitle").GetString());

            // delete for good: nothing to take back
            await Select(app, fixture.At("b.txt"));
            await Run(app, "file.delete-permanently");
            await app.WaitForElementAsync("dialog");
            await app.InvokeAsync("PrimaryButton");
            await app.WaitUntilStateAsync("deleted", s => !File.Exists(fixture.At("b.txt")) && s.Feature("fileops").GetProperty("journal").GetArrayLength() == 2);
            Assert.Equal(1, Undo(await app.StateAsync()).GetProperty("levels").GetInt32());
        });
    }

    [Fact]
    public async Task PanesFavouritesGroupsAndTheDropStackFollowARenamedFolderAndItsUndo()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Proj/inner/x.txt"] = "x", ["Proj/y.txt"] = "y", ["Other"] = Fixture.Dir, ["file.txt"] = "f",
        });
        var proj = fixture.At("Proj");
        var renamed = fixture.At("Proj2");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(proj));
            // Proj is pinned and collected in the Drop Stack; a second tab sits inside it and groups its folder "inner"
            await Select(app, proj);
            await Run(app, "favorites.add");
            await Run(app, "dropstack.add");
            await app.WaitUntilStateAsync("collected", s => s.Feature("dropstack").GetProperty("count").GetInt32() == 1);
            await Run(app, "file.open-in-new-tab");
            await app.WaitUntilStateAsync("two tabs", s => s.Window.Tabs.Count == 2);
            await app.WaitUntilStateAsync("inside", s => s.Window.Tabs[1].Panes[0].Path == proj);
            await Select(app, fixture.At("Proj/inner"));
            await Run(app, "groups.new");
            await app.WaitUntilStateAsync("grouped", s => s.Feature("groups").GetProperty("groups").GetArrayLength() == 1);
            await Run(app, "tab.previous");
            await app.WaitUntilStateAsync("back on the first tab", s => s.Window.ActiveTab == 0);
            await app.WaitForElementAsync(Row(proj));

            await Rename(app, proj, "Proj2");
            await Captured(app, 1);
            await app.WaitUntilStateAsync("everything followed", s =>
                s.Window.Tabs[1].Panes[0].Path == renamed
                && s.Feature("favorites").GetProperty("items").EnumerateArray().Any(i => i.GetProperty("path").GetString() == renamed)
                && s.Feature("groups").GetProperty("groups")[0].GetProperty("folders").EnumerateArray().Any(f => f.GetProperty("path").GetString() == fixture.At("Proj2/inner"))
                && s.Feature("dropstack").GetProperty("items")[0].GetProperty("path").GetString() == renamed);
            app.Screenshot("w_28-follow");

            // and an undo of the rename is followed back
            await Run(app, "edit.undo");
            await app.WaitUntilStateAsync("followed back", s =>
                s.Window.Tabs[1].Panes[0].Path == proj
                && s.Feature("favorites").GetProperty("items").EnumerateArray().Any(i => i.GetProperty("path").GetString() == proj)
                && s.Feature("groups").GetProperty("groups")[0].GetProperty("folders").EnumerateArray().Any(f => f.GetProperty("path").GetString() == fixture.At("Proj/inner"))
                && s.Feature("dropstack").GetProperty("items")[0].GetProperty("path").GetString() == proj);
            Assert.True(Directory.Exists(proj));
        });
    }
}
