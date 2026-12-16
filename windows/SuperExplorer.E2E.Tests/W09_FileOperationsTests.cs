using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_09 · Copy, cut, paste, duplicate, rename, new folder and the Recycle Bin. Fixtures only; the clipboard is the app's private
/// file and the Recycle Bin a folder of the test's (both set by E2E mode).
/// </summary>
public class W09_FileOperationsTests
{
    private static string Row(string path) => "entry:" + path;

    private static JsonElement Ops(AppState state) => state.Feature("fileops");

    private static List<string> Journal(AppState state) =>
        Ops(state).GetProperty("journal").EnumerateArray().Select(e => e.GetProperty("op").GetString()!).ToList();

    private static bool Quiet(AppState state) => Ops(state).GetProperty("busy").GetInt32() == 0;

    private static List<string> Cut(AppState state) =>
        Ops(state).GetProperty("cut").EnumerateArray().Select(e => Path.GetFileName(e.GetString()!)).Order().ToList();

    private static (string Name, string Text, int Selected)? Renaming(AppState state) =>
        Ops(state).GetProperty("rename") is { ValueKind: JsonValueKind.Object } rename
            ? (Path.GetFileName(rename.GetProperty("path").GetString()!), rename.GetProperty("text").GetString()!,
                rename.GetProperty("selectionLength").GetInt32())
            : null;

    private static Task Journalled(SuperExplorerApp app, int count) =>
        app.WaitUntilStateAsync($"{count} journal entries", s => Journal(s).Count == count && Quiet(s));

    private static async Task Select(SuperExplorerApp app, params string[] paths)
    {
        await app.WaitForElementAsync(Row(paths[0]));
        await app.SelectAsync(Row(paths[0]));
        foreach (var path in paths.Skip(1)) app.AddToSelection(Row(path));
        var names = paths.Select(p => Path.GetFileName(p)).Order().ToList();
        await app.WaitUntilStateAsync("selected " + string.Join(", ", names), s => s.Pane.SelectedNames.Order().SequenceEqual(names));
    }

    private static async Task Run(SuperExplorerApp app, string command) =>
        Assert.True(await app.CommandAsync(command), command + " did not run");

    /// <summary>Presses a button of the app's dialog and waits until the dialog has left (it gives the keyboard back as it goes).</summary>
    private static async Task Answer(SuperExplorerApp app, string button)
    {
        await app.InvokeAsync(button);
        await app.WaitUntilAsync("the dialog to close", e => e.WithId("dialog") == null);
    }

    private static async Task Go(SuperExplorerApp app, string folder)
    {
        var at = (await app.StateAsync()).Pane.Path;
        if (at == folder) return;
        if (at != Path.GetDirectoryName(folder))
        {
            await Run(app, "go.enclosing");
            var up = await app.WaitUntilStateAsync("one up", s => s.Pane.Path != at);
            if (up.Pane.Path == folder) return;
        }
        await app.WaitForElementAsync(Row(folder));
        await app.SelectAsync(Row(folder));
        await app.WaitUntilStateAsync("the folder is selected", s => s.Pane.SelectedNames.SequenceEqual([Path.GetFileName(folder)]));
        await Run(app, "file.open");
        await app.WaitUntilStateAsync("in " + folder, s => s.Pane.Path == folder);
    }

    [Fact]
    public async Task CopyCutPasteAndDuplicate()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["From/a.txt"] = "a", ["From/b.txt"] = "b", ["From/Folder/c.txt"] = "c", ["From/To"] = Fixture.Dir,
        });
        var from = fixture.At("From");
        var to = fixture.At("From/To");
        await SuperExplorerApp.WithAppAsync(from, async app =>
        {
            Assert.False((await app.MenuAsync(["Edit", "Paste"], perform: false)).Enabled);

            // cut, with the keys: the clipboard says so and the rows are faded
            await app.WaitForElementAsync(Row(fixture.At("From/a.txt")));
            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync(Row(fixture.At("From/a.txt")));
                await app.ClickAsync(Row(fixture.At("From/b.txt")), modifiers: "ctrl");
                await app.KeyAsync("ctrl+x");
            });
            var state = await app.WaitUntilStateAsync("two cut", s => Cut(s).SequenceEqual(["a.txt", "b.txt"]));
            Assert.True(state.App.Clipboard!.Cut);
            Assert.True((await app.MenuAsync(["Edit", "Paste"], perform: false)).Enabled);
            app.Screenshot("w_09-cut-faded");

            // paste into another folder moves, selects what arrived and ends the cut
            await app.SelectAsync(Row(to));
            await Run(app, "file.open");
            await app.WaitUntilStateAsync("in To", s => s.Pane.Path == to);
            await Run(app, "edit.paste");
            await Journalled(app, 1);
            await app.WaitUntilStateAsync("moved and selected", s => s.Pane.SelectedNames.Order().SequenceEqual(["a.txt", "b.txt"])
                && Cut(s).Count == 0 && s.App.Clipboard == null);
            Assert.False(File.Exists(fixture.At("From/a.txt")));
            Assert.Equal("a", File.ReadAllText(fixture.At("From/To/a.txt")));

            // copy keeps the originals, and the clipboard stays
            await Go(app, from);
            await app.WaitForElementAsync(Row(fixture.At("From/Folder")));
            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync(Row(fixture.At("From/Folder")));
                await app.KeyAsync("ctrl+c");
            });
            await app.WaitUntilStateAsync("copied", s => s.App.Clipboard is { Cut: false });
            await Go(app, to);
            await app.WithInputAsync(() => app.KeyAsync("ctrl+v"));
            await Journalled(app, 2);
            Assert.Equal("c", File.ReadAllText(fixture.At("From/To/Folder/c.txt")));
            Assert.Equal("c", File.ReadAllText(fixture.At("From/Folder/c.txt")));
            Assert.False((await app.StateAsync()).App.Clipboard!.Cut);

            // what another program cuts is faded too
            File.WriteAllText(Path.Combine(app.UserData, "clipboard.json"),
                JsonSerializer.Serialize(new { paths = new[] { fixture.At("From/To/a.txt") }, cut = true }));
            await app.WaitUntilStateAsync("faded", s => Cut(s).SequenceEqual(["a.txt"]));

            // files another program put there (as Explorer does: the same clipboard) are pasted the same way
            fixture.Write("outside.txt", "outside");
            File.WriteAllText(Path.Combine(app.UserData, "clipboard.json"),
                JsonSerializer.Serialize(new { paths = new[] { fixture.At("outside.txt") }, cut = false }));
            await Run(app, "edit.paste");
            await Journalled(app, 3);
            Assert.Equal("outside", File.ReadAllText(fixture.At("From/To/outside.txt")));

            // pasting where the item is makes a copy beside it, and so does Duplicate
            await Select(app, fixture.At("From/To/outside.txt"));
            await Run(app, "edit.copy");
            await Run(app, "edit.paste");
            await Journalled(app, 4);
            await Run(app, "edit.paste");
            await Journalled(app, 5);
            await app.WaitUntilStateAsync("the copies", s => s.Pane.VisibleNames!.Contains("outside - Copy.txt"));
            await Select(app, fixture.At("From/To/a.txt"));
            await Run(app, "file.duplicate");
            await Journalled(app, 6);
            await app.WaitUntilStateAsync("the duplicate is selected", s => s.Pane.SelectedNames.SequenceEqual(["a - Copy.txt"]));
            Assert.Equal(["Move", "Copy", "Copy", "Duplicate", "Duplicate", "Duplicate"], Journal(await app.StateAsync()));

            // a folder cannot go into itself, said in a sentence
            await Go(app, from);
            await Select(app, fixture.At("From/Folder"));
            await Run(app, "edit.copy");
            await app.SelectAsync(Row(fixture.At("From/Folder")));
            await Run(app, "file.open");
            await app.WaitUntilStateAsync("inside", s => s.Pane.Path == fixture.At("From/Folder"));
            await Run(app, "edit.paste");
            await app.WaitUntilAsync("the sentence", _ => app.LogLines().Any(l =>
                l.Contains("told: You can’t copy “Folder” here because a folder can’t contain itself.")));
            app.Screenshot("w_09-into-itself");
            await Answer(app, "CloseButton");
            Assert.Equal(["c.txt"], Directory.GetFileSystemEntries(fixture.At("From/Folder")).Select(Path.GetFileName));
        });
    }

    [Fact]
    public async Task ANameClashBringsWindowsDialogAndNothingIsReplacedWithoutAnAnswer()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["From/same.txt"] = "new", ["To/same.txt"] = "old",
        });
        await SuperExplorerApp.WithAppAsync(fixture.At("From"), async app =>
        {
            await Select(app, fixture.At("From/same.txt"));
            await Run(app, "edit.cut");
            await Go(app, fixture.At("To"));
            await Run(app, "edit.paste");
            await app.PressInDialogAsync("Don't move"); // Windows' dialog as it is beside the app's own progress
            await app.WaitUntilStateAsync("done", Quiet);
            Assert.Equal("old", File.ReadAllText(fixture.At("To/same.txt")));
            Assert.Equal("new", File.ReadAllText(fixture.At("From/same.txt")));
            var state = await app.StateAsync();
            Assert.Empty(Journal(state));
            Assert.True(state.App.Clipboard!.Cut); // still to be moved

            // and "replace" is the user's own choice, noted as such in the journal
            await Run(app, "edit.paste");
            await app.PressInDialogAsync("Move and Replace");
            await Journalled(app, 1);
            Assert.Equal("new", File.ReadAllText(fixture.At("To/same.txt")));
            var item = Ops(await app.StateAsync()).GetProperty("journal")[0].GetProperty("items")[0];
            Assert.True(item.GetProperty("targetExisted").GetBoolean());
        });
    }

    [Fact]
    public async Task AFolderThatMeetsAFolderDoesNotReplaceTheFilesInsideWithoutAnAnswer()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["From/Dir/same.txt"] = "new", ["From/Dir/only.txt"] = "only", ["To/Dir/same.txt"] = "old",
        });
        await SuperExplorerApp.WithAppAsync(fixture.At("From"), async app =>
        {
            await Select(app, fixture.At("From/Dir"));
            await Run(app, "edit.cut");
            await Go(app, fixture.At("To"));
            await Run(app, "edit.paste");
            await app.PressInDialogAsync("Yes"); // "Do you still want to merge this folder?"
            await app.PressInDialogAsync("Don't move"); // and then about each file
            await app.WaitUntilStateAsync("done", Quiet);
            Assert.Equal("old", File.ReadAllText(fixture.At("To/Dir/same.txt")));
            Assert.Equal("new", File.ReadAllText(fixture.At("From/Dir/same.txt"))); // skipped, so it stayed
            Assert.Equal("only", File.ReadAllText(fixture.At("To/Dir/only.txt")));
        });
    }

    [Fact]
    public async Task NewItemsAreRenamedInPlaceAndTabGoesOn()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["b.txt"] = "b", ["c.tar.gz"] = "c" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync(Row(fixture.At("b.txt")));
            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("ctrl+shift+n");
                await app.WaitUntilStateAsync("the new folder is being named",
                    s => Renaming(s) is ("New folder", "New folder", 10) && s.Pane.SelectedNames.SequenceEqual(["New folder"]));
                await app.TypeAsync("Alpha");
                await app.KeyAsync("enter");
            });
            await app.WaitUntilStateAsync("named", s => Quiet(s) && Renaming(s) == null && s.Pane.SelectedNames.SequenceEqual(["Alpha"]));
            Assert.True(Directory.Exists(fixture.At("Alpha")));

            await Run(app, "file.new-text-file");
            await app.WaitUntilStateAsync("a text file", s => Renaming(s) is ("New Text Document.txt", _, 17));
            await app.WithInputAsync(async () =>
            {
                await app.KeyAsync("escape");
                await app.WaitUntilStateAsync("cancelled", s => Renaming(s) == null);
                Assert.True(File.Exists(fixture.At("New Text Document.txt")));

                // F2 selects the name without its extension; Tab renames and goes on to the next item
                await app.ClickAsync(Row(fixture.At("b.txt")));
                await app.KeyAsync("f2");
                await app.WaitUntilStateAsync("b is being named", s => Renaming(s) is ("b.txt", "b.txt", 1));
                await app.TypeAsync("a1");
                app.Screenshot("w_09-rename");
                await app.KeyAsync("tab");
                await app.WaitUntilStateAsync("the next one", s => Renaming(s) is ("c.tar.gz", _, 1) && File.Exists(fixture.At("a1.txt")));
                await app.KeyAsync("escape");
            });
            Assert.Equal("b", File.ReadAllText(fixture.At("a1.txt")));
            Assert.Equal(["NewFolder", "Rename", "NewFile", "Rename"], Journal(await app.StateAsync()));
        });
    }

    [Fact]
    public async Task ChangingAnExtensionAsksAndATakenNameIsRefused()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "a", ["b.txt"] = "b" });
        var a = fixture.At("a.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            async Task Rename(string to)
            {
                await Select(app, a);
                await Run(app, "file.rename");
                await app.WaitUntilStateAsync("naming", s => Renaming(s) != null);
                app.SetText("rename.box", to);
                // posted into the app: activating the window for real input would take the focus out of the box first
                app.PostKey("enter");
            }

            await Rename("a.md");
            await app.WaitForElementAsync("dialog");
            await Answer(app, "CloseButton"); // No
            await app.WaitUntilStateAsync("as it was", Quiet);
            Assert.True(File.Exists(a));

            await Rename("b.txt");
            await app.WaitUntilAsync("refused", _ => app.LogLines().Any(l => l.Contains("told: “a.txt” couldn’t be renamed.")));
            await Answer(app, "CloseButton");
            Assert.Equal("a", File.ReadAllText(a));
            Assert.Equal("b", File.ReadAllText(fixture.At("b.txt")));

            await Rename("a.md");
            await app.WaitForElementAsync("dialog");
            await Answer(app, "PrimaryButton"); // Yes
            await Journalled(app, 1);
            Assert.Equal("a", File.ReadAllText(fixture.At("a.md")));
        });
    }

    [Fact]
    public async Task DeleteGoesToTheRecycleBinAndShiftDeleteAsksFirst()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["keep.txt"] = "k", ["old.txt"] = "old", ["Gone/inner.txt"] = "i",
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var bin = Path.Combine(app.UserData, "RecycleBin");
            await app.WaitForElementAsync(Row(fixture.At("old.txt")));
            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync(Row(fixture.At("old.txt")));
                await app.KeyAsync("delete");
            });
            await Journalled(app, 1);
            Assert.False(File.Exists(fixture.At("old.txt")));
            Assert.Equal("old", File.ReadAllText(Path.Combine(bin, "old.txt")));

            // a folder that is being shown and watched elsewhere in the history can go too
            await Select(app, fixture.At("Gone"));
            await app.WithInputAsync(() => app.KeyAsync("shift+delete"));
            await app.WaitForElementAsync("dialog");
            app.Screenshot("w_09-delete-asks");
            await Answer(app, "CloseButton"); // Cancel
            await app.WaitUntilStateAsync("kept", Quiet);
            Assert.True(File.Exists(fixture.At("Gone/inner.txt")));

            await Select(app, fixture.At("Gone"));
            await Run(app, "file.delete-permanently");
            await app.WaitForElementAsync("dialog");
            await Answer(app, "PrimaryButton");
            await Journalled(app, 2);
            Assert.False(Directory.Exists(fixture.At("Gone")));
            Assert.False(Path.Exists(Path.Combine(bin, "Gone")));
            Assert.Equal(["Recycle", "Delete"], Journal(await app.StateAsync()));
            Assert.Equal(["keep.txt"], (await app.StateAsync()).Pane.VisibleNames);
        });
    }
}
