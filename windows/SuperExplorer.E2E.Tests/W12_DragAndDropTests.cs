using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_12 · Drag and drop like Explorer. The rules and what a drop does are driven through the seam <c>dragdrop.e2e-drop</c> (it
/// hands the target what the system hands it); the real drags — a file dragged from the list, a drag from another program — are the
/// last act of their test, because a drag session is modal. Fixtures only.
/// </summary>
public class W12_DragAndDropTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(60);

    private static Fixture Files() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["Target/keep.txt"] = "k", ["Inbox"] = Fixture.Dir, ["Source/a.txt"] = "a", ["Source/b.txt"] = "b",
        ["Source/Folder/inner.txt"] = "i", ["Source/Folder/Deep"] = Fixture.Dir, ["loose.txt"] = "l", ["loose2.txt"] = "l2",
    });

    private static async Task<JsonElement> DropAsync(SuperExplorerApp app, string[] paths, string target,
        string[]? keys = null, string phase = "drop", string[]? offered = null)
    {
        var request = new Dictionary<string, object?> { ["paths"] = paths, ["target"] = target, ["keys"] = keys ?? [], ["phase"] = phase };
        if (offered != null) request["offered"] = offered;
        return await app.SendAsync("dragdrop.e2e-drop", request);
    }

    private static string Text(JsonElement e, string name) => e.GetProperty(name).GetString()!;

    private static async Task<AppState> QuietAsync(SuperExplorerApp app) => await app.WaitUntilStateAsync("no operation busy",
        s => s.Feature("fileops").GetProperty("busy").GetInt32() == 0
            && s.Feature("transfers").GetProperty("running").GetArrayLength() == 0, Long);

    private static List<string> Journal(AppState state, string op) =>
        state.Feature("fileops").GetProperty("journal").EnumerateArray().Where(e => e.GetProperty("op").GetString() == op)
            .SelectMany(e => e.GetProperty("items").EnumerateArray().Select(i => Path.GetFileName(i.GetProperty("to").GetString() ?? "")))
            .ToList();

    private static List<string> Names(string folder) =>
        Directory.GetFileSystemEntries(folder).Select(p => Path.GetFileName(p)).Order().ToList();

    [Fact]
    public async Task ADropMovesWithinADriveCopiesWithCtrlMovesWithShiftAndMakesAShortcutWithAlt()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var target = "entry:" + fixture.At("Target");

            // no key, the same drive: a move; the source is told "copy" so it never deletes what the app has moved
            var answer = await DropAsync(app, [fixture.At("loose.txt")], target);
            Assert.Equal("move", Text(answer, "decision"));
            Assert.Equal("Move to Target", Text(answer, "caption"));
            await QuietAsync(app);
            Assert.False(File.Exists(fixture.At("loose.txt")));
            Assert.True(File.Exists(fixture.At("Target/loose.txt")));

            // Ctrl copies
            answer = await DropAsync(app, [fixture.At("Source/a.txt")], target, ["ctrl"]);
            Assert.Equal("copy", Text(answer, "decision"));
            await QuietAsync(app);
            Assert.True(File.Exists(fixture.At("Source/a.txt")) && File.Exists(fixture.At("Target/a.txt")));

            // Shift moves, also when the source offers only to copy it is no drop
            answer = await DropAsync(app, [fixture.At("Source/b.txt")], target, ["shift"], offered: ["copy"]);
            Assert.Equal("refused:Unsupported", Text(answer, "decision"));
            Assert.Equal("None", Text(answer, "answer"));
            Assert.True(File.Exists(fixture.At("Source/b.txt")));
            answer = await DropAsync(app, [fixture.At("Source/b.txt")], target, ["shift"]);
            Assert.Equal("move", Text(answer, "decision"));
            await QuietAsync(app);
            Assert.False(File.Exists(fixture.At("Source/b.txt")));
            Assert.True(File.Exists(fixture.At("Target/b.txt")));

            // Alt makes a shortcut and leaves the file where it is
            answer = await DropAsync(app, [fixture.At("Source/Folder/inner.txt")], target, ["alt"]);
            Assert.Equal("link", Text(answer, "decision"));
            var state = await QuietAsync(app);
            Assert.True(File.Exists(fixture.At("Source/Folder/inner.txt")));
            var shortcut = fixture.At("Target/inner.txt - Shortcut.lnk");
            Assert.True(File.Exists(shortcut) && new FileInfo(shortcut).Length > 50);
            Assert.Contains("inner.txt - Shortcut.lnk", Journal(state, "NewFile"));
            answer = await DropAsync(app, [fixture.At("Source/Folder/inner.txt")], target, ["ctrl", "shift"]);
            await QuietAsync(app);
            Assert.True(File.Exists(fixture.At("Target/inner.txt - Shortcut (2).lnk")));

            Assert.Equal(["loose.txt"], Journal(state, "Move").Where(n => n == "loose.txt").ToList());
            Assert.Contains("a.txt", Journal(state, "Copy"));
            app.Screenshot("w_12-drop-rules");
        });
    }

    [Fact]
    public async Task AFolderNeverGoesIntoItselfOrItsSubfolderAndWhatIsAlreadyThereIsLeftAlone()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var before = Names(fixture.At("Source"));
            // a refusal is "no" to the source and does nothing at all
            foreach (var target in new[] { "sidebar:" + fixture.At("Source/Folder"), "crumb:" + fixture.At("Source/Folder/Deep"),
                         "entry:" + fixture.At("Source")})
            {
                var answer = await DropAsync(app, [fixture.At("Source")], target);
                Assert.Equal("refused:IntoItself", Text(answer, "decision"));
                Assert.Equal("None", Text(answer, "answer"));
                answer = await DropAsync(app, [fixture.At("Source")], target, ["ctrl"]);
                Assert.Equal("refused:IntoItself", Text(answer, "decision"));
            }
            Assert.Equal(before, Names(fixture.At("Source")));

            // into a place the item is in
            var already = await DropAsync(app, [fixture.At("Target/keep.txt")], "entry:" + fixture.At("Target"));
            Assert.Equal("refused:AlreadyThere", Text(already, "decision"));
            // a folder dragged with a file of its own: the file travels with the folder
            var together = await DropAsync(app, [fixture.At("Source"), fixture.At("Source/a.txt")], "entry:" + fixture.At("Target"));
            Assert.Equal(1, together.GetProperty("items").GetArrayLength());
            await QuietAsync(app);
            Assert.True(File.Exists(fixture.At("Target/Source/a.txt")));
            // a file is no folder: the background (this pane's folder) takes it
            var onFile = await DropAsync(app, [fixture.At("loose.txt")], "entry:" + fixture.At("loose2.txt"));
            Assert.Equal("refused:AlreadyThere", Text(onFile, "decision"));
            var state = await app.StateAsync();
            Assert.Contains(state.Feature("dragdrop").GetProperty("log").EnumerateArray(),
                r => Text(r, "outcome") == "refused:IntoItself");
        });
    }

    [Fact]
    public async Task TheListBackgroundTakesTheDropIntoTheFolderTheListShows()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.At("Target"), async app =>
        {
            var answer = await DropAsync(app, [fixture.At("loose.txt"), fixture.At("loose2.txt")], "background");
            Assert.Equal("move", Text(answer, "decision"));
            await app.WaitForElementAsync("entry:" + fixture.At("Target/loose2.txt"));
            var state = await QuietAsync(app);
            Assert.Equal(["loose.txt", "loose2.txt"], state.Pane.SelectedNames.Order().ToList()); // what arrived is selected
            Assert.False(File.Exists(fixture.At("loose.txt")));
        });
    }

    [Fact]
    public async Task ADragRestingOnAFolderOpensItAndOneThatCannotDropDoesNot()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            // into itself: the folder takes nothing, so it is not opened either
            await DropAsync(app, [fixture.At("Source")], "entry:" + fixture.At("Source"), phase: "hover");
            await Task.Delay(1200);
            var state = await app.StateAsync();
            Assert.Equal(fixture.Path, state.Pane.Path, ignoreCase: true);
            Assert.Equal(0, state.Feature("dragdrop").GetProperty("springs").GetInt32());

            await DropAsync(app, [fixture.At("loose.txt")], "entry:" + fixture.At("Target"), phase: "hover");
            state = await app.WaitUntilStateAsync("the folder opened", s => string.Equals(s.Pane.Path, fixture.At("Target"),
                StringComparison.OrdinalIgnoreCase), Long);
            Assert.Equal(1, state.Feature("dragdrop").GetProperty("springs").GetInt32());
            // leaving ends the wait: nothing opens later
            await DropAsync(app, [fixture.At("loose.txt")], "entry:" + fixture.At("Target"), phase: "leave");
            state = await app.StateAsync();
            Assert.Null(state.Feature("dragdrop").GetProperty("hovering").GetString());
        }, env: new Dictionary<string, string> { ["SE_SPRING_DELAY_MS"] = "300" });
    }

    [Fact]
    public async Task ADropIsATransferWithProgressAndCancel()
    {
        const int size = 4 << 20;
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["From/a.bin"] = Fixture.Bytes(size), ["From/bb.bin"] = Fixture.Bytes(size), ["From/ccc.bin"] = Fixture.Bytes(size),
            ["To"] = Fixture.Dir,
        });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await DropAsync(app, [fixture.At("From/a.bin"), fixture.At("From/bb.bin"), fixture.At("From/ccc.bin")],
                "entry:" + fixture.At("To"), ["ctrl"]);
            await app.WaitUntilStateAsync("the ring", s => s.Feature("transfers").GetProperty("running").EnumerateArray()
                .Any(r => r.GetProperty("visible").GetBoolean()), Long);
            Assert.True(await app.CommandAsync("transfers.show"));
            await app.WaitUntilAsync("the list", e => e.WithId("transfers.cancel:0") != null);
            var state = await app.WaitUntilStateAsync("part of the second file", s => s.Feature("transfers").GetProperty("running")
                .EnumerateArray().Any(r => r.GetProperty("title").GetString() == "Copying 3 items to “To”"
                    && r.GetProperty("current").GetString() == "bb.bin" && r.GetProperty("bytesDone").GetInt64() > size + size / 4), Long);
            // the list is a light-dismiss popup: when something else takes the focus it closes, so it is opened again if need be
            for (var attempt = 0; attempt < 6 && app.Element("transfers.cancel:0") == null; attempt++)
            {
                await app.CommandAsync("transfers.show");
                await Task.Delay(400);
            }
            await app.InvokeAsync("transfers.cancel:0");
            await QuietAsync(app);
            Assert.Equal(["a.bin"], Names(fixture.At("To"))); // finished files stay, the half-written one is gone
            Assert.Equal(["a.bin", "bb.bin", "ccc.bin"], Names(fixture.At("From")));
            Assert.Null(app.Element("dialog"));
        }, env: new Dictionary<string, string> { ["SE_COPY_THROTTLE_MS"] = "250" });
    }

    [Fact]
    public async Task ASidebarRowAndACrumbTakeDropsIntoTheirFolder()
    {
        using var fixture = Files();
        fixture.Write("quick-access.txt", fixture.At("Inbox") + "\r\n");
        await SuperExplorerApp.WithAppAsync(fixture.At("Source/Folder"), async app =>
        {
            await app.WaitForElementAsync("sidebar:" + fixture.At("Inbox"));
            var answer = await DropAsync(app, [fixture.At("loose.txt")], "sidebar:" + fixture.At("Inbox"));
            Assert.Equal("move", Text(answer, "decision"));
            await QuietAsync(app);
            Assert.True(File.Exists(fixture.At("Inbox/loose.txt")));
            // the crumb of a folder above the one shown
            answer = await DropAsync(app, [fixture.At("loose2.txt")], "crumb:" + fixture.At("Source"));
            await QuietAsync(app);
            Assert.True(File.Exists(fixture.At("Source/loose2.txt")));
        }, env: new Dictionary<string, string> { ["SE_QUICK_ACCESS"] = fixture.At("quick-access.txt") });
    }

    [Fact]
    public async Task FilesDraggedFromAnotherProgramAreMovedWithinADriveAndTheSourceIsToldCopy()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("entry:" + fixture.At("Target"));
            var effect = await app.DropFilesAsync([fixture.At("loose.txt")], "entry:" + fixture.At("Target"));
            Assert.Equal("Copy", effect); // never "move": the source would delete what it thinks it copied
            await app.WaitUntilStateAsync("moved", s => File.Exists(fixture.At("Target/loose.txt")), Long);
            Assert.False(File.Exists(fixture.At("loose.txt")));
            var state = await QuietAsync(app);
            Assert.Contains("loose.txt", Journal(state, "Move"));
            // the folder under the pointer decides: a file row is no target, the list's folder takes the drop
            Assert.Contains(state.Feature("dragdrop").GetProperty("log").EnumerateArray(), r => Text(r, "target").StartsWith("entry:"));
        });
    }

    [Fact]
    public async Task ARealDragFromTheListOntoAFolderRowMovesTheFileWithAnImageAndACount()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var elements = await app.WaitUntilAsync("the rows", e => e.WithId("entry:" + fixture.At("loose.txt")) != null
                && e.WithId("entry:" + fixture.At("Target")) != null);
            await app.SelectAsync("entry:" + fixture.At("loose.txt"));
            var from = elements.WithId("entry:" + fixture.At("loose.txt"))!.Bounds;
            var to = elements.WithId("entry:" + fixture.At("Target"))!.Bounds;
            // the file's own name; the real mouse, the real drag session. Last act of the test
            await app.DragAndDropAsync(from.X + 44, from.Y + from.Height / 2, to.X + 44, to.Y + to.Height / 2);
            var state = await app.WaitUntilStateAsync("moved", s => File.Exists(fixture.At("Target/loose.txt")), Long);
            Assert.False(File.Exists(fixture.At("loose.txt")));
            var drag = state.Feature("dragdrop");
            Assert.Equal(1, drag.GetProperty("started").GetInt32());
            Assert.Equal(1, drag.GetProperty("lastDrag").GetProperty("count").GetInt32());
            Assert.Matches(@"^\d+x\d+$", drag.GetProperty("lastDrag").GetProperty("image").GetString()); // the icon and the name, drawn
            Assert.Null(drag.GetProperty("ownDrag").GetString()); // over: nothing is "ours" any more
            await QuietAsync(app);
            await app.WaitUntilAsync("the row has left the list", e => e.WithId("entry:" + fixture.At("loose.txt")) == null);
            app.Screenshot("w_12-drag-and-drop");
        });
    }

    [Fact]
    public async Task ARealDragFromTheListOntoASidebarRowGoesIntoThatFolder()
    {
        using var fixture = Files();
        fixture.Write("quick-access.txt", fixture.At("Inbox") + "\r\n");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var elements = await app.WaitUntilAsync("the rows", e => e.WithId("entry:" + fixture.At("loose.txt")) != null
                && e.WithId("sidebar:" + fixture.At("Inbox")) != null);
            await app.SelectAsync("entry:" + fixture.At("loose.txt"));
            var from = elements.WithId("entry:" + fixture.At("loose.txt"))!.Bounds;
            var to = elements.WithId("sidebar:" + fixture.At("Inbox"))!.Bounds;
            await app.DragAndDropAsync(from.X + 44, from.Y + from.Height / 2, to.X + 70, to.Y + to.Height / 2);
            await app.WaitUntilStateAsync("moved", s => File.Exists(fixture.At("Inbox/loose.txt")), Long);
            Assert.False(File.Exists(fixture.At("loose.txt")));
        }, env: new Dictionary<string, string> { ["SE_QUICK_ACCESS"] = fixture.At("quick-access.txt") });
    }

    [Fact]
    public async Task ARealDragOfTwoFilesFromTheIconViewOntoAFolderTileMovesBoth()
    {
        using var fixture = Files();
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            Assert.True(await app.CommandAsync("view.as-icons"));
            var elements = await app.WaitUntilAsync("the tiles", e => e.WithId("entry:" + fixture.At("loose.txt")) != null
                && e.WithId("entry:" + fixture.At("loose2.txt")) != null && e.WithId("entry:" + fixture.At("Target")) != null);
            await app.SelectAsync("entry:" + fixture.At("loose.txt"));
            app.AddToSelection("entry:" + fixture.At("loose2.txt"));
            var from = elements.WithId("entry:" + fixture.At("loose.txt"))!.Bounds;
            var to = elements.WithId("entry:" + fixture.At("Target"))!.Bounds;
            await app.DragAndDropAsync(from.X + from.Width / 2, from.Y + 24, to.X + to.Width / 2, to.Y + 24);
            var state = await app.WaitUntilStateAsync("moved", s => File.Exists(fixture.At("Target/loose.txt"))
                && File.Exists(fixture.At("Target/loose2.txt")), Long);
            Assert.Equal(2, state.Feature("dragdrop").GetProperty("lastDrag").GetProperty("count").GetInt32());
        });
    }
}
