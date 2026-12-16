using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_25 · Drop Stack. Collecting, Move all / Copy all, following moves, a missing item and an unplugged drive, the card switched off.
/// A drop on the card, and the begin and end of the stack's own drag, are handed to the real code through the app's test seams; the
/// real drag out is the last act of its test (a drag session is modal). Fixtures only; the folder picker answers from a file.
/// </summary>
public class W25_DropStackTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(60);

    private static Fixture Files() => Fixture.Make(new Dictionary<string, Fixture.Item>
    {
        ["A/a1.txt"] = "aaaaa", ["A/a2.txt"] = "aa", ["B/b1.txt"] = "bbbbbbbb", ["B/Sub/inner.txt"] = "i", ["Dest/keep.txt"] = "k",
        ["Other"] = Fixture.Dir,
    });

    private static JsonElement Stack(AppState state) => state.Feature("dropstack");

    private static List<string> Paths(AppState state) =>
        Stack(state).GetProperty("items").EnumerateArray().Select(i => i.GetProperty("path").GetString()!).ToList();

    private static JsonElement Item(AppState state, string path) =>
        Stack(state).GetProperty("items").EnumerateArray().First(i => i.GetProperty("path").GetString() == path);

    private static Task<AppState> WaitForItemsAsync(SuperExplorerApp app, params string[] paths) => app.WaitUntilStateAsync(
        "the stack holds " + string.Join(", ", paths.Select(System.IO.Path.GetFileName)),
        s => s.Features.ContainsKey("dropstack") && Paths(s).Select(p => p.ToUpperInvariant()).Order()
            .SequenceEqual(paths.Select(p => p.ToUpperInvariant()).Order()), Long);

    private static Task<JsonElement> DropOnCardAsync(SuperExplorerApp app, params string[] paths) =>
        app.SendAsync("dropstack.e2e-drop", new Dictionary<string, object?> { ["paths"] = paths });

    private static void Pick(SuperExplorerApp app, string folder) =>
        File.WriteAllText(System.IO.Path.Combine(app.UserData, "e2e-dropstack-pick.json"), JsonSerializer.Serialize(new { path = folder }));

    private static Task<AppState> QuietAsync(SuperExplorerApp app) => app.WaitUntilStateAsync("nothing under way",
        s => !Stack(s).GetProperty("busy").GetBoolean() && s.Feature("transfers").GetProperty("running").GetArrayLength() == 0, Long);

    [Fact]
    public async Task FilesFromTwoFoldersAreCollectedListedAndRemoved()
    {
        using var fixture = Files();
        string a1 = fixture.At("A/a1.txt"), a2 = fixture.At("A/a2.txt"), b1 = fixture.At("B/b1.txt"), sub = fixture.At("B/Sub");
        await SuperExplorerApp.WithAppAsync(fixture.At("A"), async app =>
        {
            // empty: a place to drop on, with its words
            await app.WaitForElementAsync("dropstack.empty");
            Assert.Contains("Drag files here to collect them, then move them together", app.Elements().WithId("dropstack.empty")!.Name);

            var answer = await DropOnCardAsync(app, a1, a2);
            Assert.Equal("Copy", answer.GetProperty("operation").GetString()); // never "move": the source must not delete what is only collected
            await DropOnCardAsync(app, b1, sub, a1, "relative.txt"); // a repeat and a non-path are left out
            var state = await WaitForItemsAsync(app, a1, a2, b1, sub);
            Assert.Equal(["a1.txt", "a2.txt", "b1.txt", "Sub"], Stack(state).GetProperty("items").EnumerateArray()
                .Select(i => i.GetProperty("name").GetString()!).ToList());
            Assert.Equal(2, Stack(state).GetProperty("folders").GetInt32());
            // sizes of the files only; the folder's is not known without a walk
            state = await app.WaitUntilStateAsync("sizes are known", s => Stack(s).GetProperty("note").ValueKind == JsonValueKind.String, Long);
            Assert.StartsWith("4 items from 2 folders · ", Stack(state).GetProperty("summary").GetString());
            Assert.Equal("A", Item(state, a1).GetProperty("source").GetString());
            Assert.True(Item(state, sub).GetProperty("isFolder").GetBoolean());

            // the card: count on the fan, one row per item with a remove button
            var elements = await app.WaitUntilAsync("the card is drawn", els => els.WithId("dropstack.row:" + sub) != null);
            Assert.NotNull(elements.WithId("dropstack.fan"));
            Assert.Equal("4", elements.WithId("dropstack.count")!.Name);
            Assert.Equal(4, elements.Where(e => e.Id.StartsWith("dropstack.remove:", StringComparison.Ordinal)).Count());
            Assert.NotNull(elements.WithId("dropstack.move-all"));
            Assert.NotNull(elements.WithId("dropstack.copy-all"));
            Assert.NotNull(elements.WithId("dropstack.keep"));
            app.Screenshot("w_25-drop-stack");

            // Favorites is still on screen above the bottom of a default window
            Assert.True(app.Elements().WithId("sidebar.section:favorites")!.Bounds.Bottom < state.Window.Frame.Height);

            await app.InvokeAsync("dropstack.remove:" + b1);
            await WaitForItemsAsync(app, a1, a2, sub);

            // File ▸ Add to Drop Stack takes the selection; the right-click menu has the line too
            await app.SelectAsync("entry:" + a1);
            Assert.True((await app.MenuAsync(["File", "Add to Drop Stack"], perform: false)).Enabled);
            await app.SelectAsync("entry:" + fixture.At("A/a2.txt"));
            await app.InvokeAsync("dropstack.remove:" + a2);
            await WaitForItemsAsync(app, a1, sub);
            Assert.True((await app.MenuAsync(["File", "Add to Drop Stack"])).Performed);
            await WaitForItemsAsync(app, a1, a2, sub);
            await app.SendAsync("contextmenu.build");
            var menu = (await app.StateAsync()).Feature("contextmenu").GetProperty("items").EnumerateArray()
                .Select(i => i.GetProperty("id").GetString()).ToList();
            Assert.Contains("dropstack.add", menu);

            // hide the list, clear
            await app.InvokeAsync("dropstack.toggle-items");
            await app.WaitUntilStateAsync("list closed", s => !Stack(s).GetProperty("expanded").GetBoolean());
            await app.WaitUntilAsync("no rows", els => els.WithId("dropstack.row:" + a1) == null);
            await app.InvokeAsync("dropstack.clear");
            await WaitForItemsAsync(app);
            await app.WaitForElementAsync("dropstack.empty");
        });
    }

    [Fact]
    public async Task MoveAllRunsAsATransferNeverOverwritesAndLeavesTheStack()
    {
        using var fixture = Files();
        string a1 = fixture.At("A/a1.txt"), b1 = fixture.At("B/b1.txt"), sub = fixture.At("B/Sub"), inner = fixture.At("B/Sub/inner.txt");
        fixture.Write("A/keep.txt", "mine");
        string clash = fixture.At("A/keep.txt");
        await SuperExplorerApp.WithAppAsync(fixture.At("A"), async app =>
        {
            await DropOnCardAsync(app, a1, b1, sub, inner, clash);
            await WaitForItemsAsync(app, a1, b1, sub, inner, clash);
            Pick(app, fixture.At("Dest"));
            Assert.True(await app.CommandAsync("dropstack.move-all"));
            var state = await app.WaitUntilStateAsync("the move is done and the stack is empty",
                s => Paths(s).Count == 0 && !Stack(s).GetProperty("busy").GetBoolean(), Long);
            await QuietAsync(app);
            Assert.Equal(Names(fixture.At("Dest")), ["a1.txt", "b1.txt", "keep - Copy.txt", "keep.txt", "Sub"]);
            Assert.Equal("k", File.ReadAllText(fixture.At("Dest/keep.txt"))); // never overwritten
            Assert.Equal("mine", File.ReadAllText(fixture.At("Dest/keep - Copy.txt")));
            Assert.True(File.Exists(fixture.At("Dest/Sub/inner.txt"))); // the item inside a moved folder travelled with it
            Assert.False(File.Exists(a1) || File.Exists(b1) || Directory.Exists(sub));
            Assert.Equal("Moved 5 items to Dest.", Stack(state).GetProperty("notice").GetProperty("text").GetString());
            Assert.Equal("move", Stack(state).GetProperty("lastAsk").GetProperty("mode").GetString());
            // a transfer like any other: it is in the journal
            var journal = state.Feature("fileops").GetProperty("journal").EnumerateArray()
                .Where(e => e.GetProperty("op").GetString() == "Move").ToList();
            Assert.NotEmpty(journal);
            // saved in the same turn
            Assert.Equal(0, JsonDocument.Parse(File.ReadAllText(System.IO.Path.Combine(app.UserData, "settings", "dropstack.json")))
                .RootElement.GetProperty("items").GetArrayLength());
        });
    }

    [Fact]
    public async Task KeepingTheStackFollowsTheItemsAndACopyChangesNothing()
    {
        using var fixture = Files();
        string a1 = fixture.At("A/a1.txt"), b1 = fixture.At("B/b1.txt");
        await SuperExplorerApp.WithAppAsync(fixture.At("A"), async app =>
        {
            await DropOnCardAsync(app, a1, b1);
            await WaitForItemsAsync(app, a1, b1);

            // Copy all: the stack still points at the originals
            Pick(app, fixture.At("Dest"));
            Assert.True(await app.CommandAsync("dropstack.copy-all"));
            var state = await app.WaitUntilStateAsync("copied", s => Stack(s).GetProperty("notice").ValueKind == JsonValueKind.Object
                && Stack(s).GetProperty("notice").GetProperty("text").GetString()!.StartsWith("Copied 2 items", StringComparison.Ordinal), Long);
            await QuietAsync(app);
            Assert.Equal(2, Paths(state).Count);
            Assert.True(File.Exists(a1) && File.Exists(fixture.At("Dest/a1.txt")));

            // Keep the stack after moving: the items follow to where they are now
            await app.InvokeAsync("dropstack.keep");
            await app.WaitUntilStateAsync("keep is on", s => Stack(s).GetProperty("keep").GetBoolean());
            Pick(app, fixture.At("Other"));
            Assert.True(await app.CommandAsync("dropstack.move-all"));
            state = await app.WaitUntilStateAsync("followed",
                s => Paths(s).Count == 2 && Paths(s).All(p => p.StartsWith(fixture.At("Other"), StringComparison.OrdinalIgnoreCase)), Long);
            await QuietAsync(app);
            Assert.True(File.Exists(fixture.At("Other/a1.txt")) && File.Exists(fixture.At("Other/b1.txt")));
            Assert.Equal(2, Stack(state).GetProperty("available").GetInt32());

            // a cancelled picker does nothing
            Assert.True(await app.CommandAsync("dropstack.move-all"));
            await Task.Delay(400);
            Assert.Equal(2, Paths(await app.StateAsync()).Count);
        });
    }

    [Fact]
    public async Task ItemsFollowMovesLeaveWhenRecycledAndTheOwnDragIsJudgedFromTheJournal()
    {
        using var fixture = Files();
        string a1 = fixture.At("A/a1.txt"), a2 = fixture.At("loose.txt"), b1 = fixture.At("B/b1.txt");
        fixture.Write("loose.txt", "l");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await DropOnCardAsync(app, a1, a2, b1);
            await WaitForItemsAsync(app, a1, a2, b1);

            // a move that is nobody's drag of the stack: the item stays, at its new place
            await app.SendAsync("dragdrop.e2e-drop", new Dictionary<string, object?>
                { ["paths"] = new[] { a1 }, ["target"] = "entry:" + fixture.At("Other"), ["own"] = true });
            await QuietAsync(app);
            await WaitForItemsAsync(app, fixture.At("Other/a1.txt"), a2, b1);

            // recycled: it leaves
            await app.SelectAsync("entry:" + a2);
            Assert.True(await app.CommandAsync("file.delete"));
            await WaitForItemsAsync(app, fixture.At("Other/a1.txt"), b1);

            // the stack's own drag, dropped in a folder of this app: a move of what it carried is its drop, so the items leave
            await app.SendAsync("dropstack.e2e-drag", new Dictionary<string, object?> { ["phase"] = "begin" });
            await app.SendAsync("dragdrop.e2e-drop", new Dictionary<string, object?>
                { ["paths"] = new[] { b1 }, ["target"] = "entry:" + fixture.At("Dest"), ["own"] = true });
            await QuietAsync(app);
            await app.SendAsync("dropstack.e2e-drag", new Dictionary<string, object?> { ["phase"] = "end", ["moved"] = true });
            await WaitForItemsAsync(app, fixture.At("Other/a1.txt"));
            Assert.True(File.Exists(fixture.At("Dest/b1.txt")));

            // with "keep" on the same drop follows instead
            await app.InvokeAsync("dropstack.keep");
            await app.WaitUntilStateAsync("keep is on", s => Stack(s).GetProperty("keep").GetBoolean());
            await app.SendAsync("dropstack.e2e-drag", new Dictionary<string, object?> { ["phase"] = "begin" });
            await app.SendAsync("dragdrop.e2e-drop", new Dictionary<string, object?>
                { ["paths"] = new[] { fixture.At("Other/a1.txt") }, ["target"] = "entry:" + fixture.At("Dest"), ["own"] = true });
            await QuietAsync(app);
            await WaitForItemsAsync(app, fixture.At("Dest/a1.txt"));
        });
    }

    [Fact]
    public async Task AnItemThatIsGoneLingersThenLeavesAndOneOnAnUnpluggedDriveStays()
    {
        using var fixture = Files();
        using var drives = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Usb/report.txt"] = "r", ["Usb/more.txt"] = "m" });
        string a1 = fixture.At("A/a1.txt"), a2 = fixture.At("A/a2.txt"), report = drives.At("Usb/report.txt"), more = drives.At("Usb/more.txt");
        var env = new Dictionary<string, string> { ["SE_VOLUMES_DIR"] = drives.Path, ["SE_DROPSTACK_LINGER_MS"] = "4000" };
        await SuperExplorerApp.WithAppAsync(fixture.At("A"), async app =>
        {
            await DropOnCardAsync(app, a1, a2, report, more);
            await WaitForItemsAsync(app, a1, a2, report, more);

            // deleted behind the app's back: "Missing — removing", then gone, with a line that says so
            File.Delete(a1);
            var state = await app.WaitUntilStateAsync("missing", s => Paths(s).Contains(a1) && Item(s, a1).GetProperty("vanishing").GetBoolean(), Long);
            Assert.Equal("missing", Item(state, a1).GetProperty("state").GetString());
            Assert.NotNull((await app.WaitUntilAsync("the row says so", els => els.WithId("dropstack.row:" + a1) != null)).WithId("dropstack.row:" + a1));
            app.Screenshot("w_25-drop-stack-missing");
            state = await app.WaitUntilStateAsync("it left", s => !Paths(s).Contains(a1), Long);
            Assert.Contains("is no longer there", Stack(state).GetProperty("notice").GetProperty("text").GetString());

            // a file that comes back during the linger stays (an editor that saves by replacing)
            File.Move(a2, a2 + ".old");
            await app.WaitUntilStateAsync("a2 missing", s => Item(s, a2).GetProperty("vanishing").GetBoolean(), Long);
            File.Move(a2 + ".old", a2);
            await app.WaitUntilStateAsync("a2 is back", s => !Item(s, a2).GetProperty("vanishing").GetBoolean(), Long);
            await Task.Delay(5000);
            Assert.Contains(a2, Paths(await app.StateAsync()));

            // the drive goes: its items only look gone. They stay, dimmed, and are left out of a transfer
            var moved = System.IO.Path.Combine(drives.Path, "Usb-away");
            Directory.Move(drives.At("Usb"), moved);
            state = await app.WaitUntilStateAsync("offline", s => Item(s, report).GetProperty("state").GetString() == "offline", Long);
            Assert.False(Item(state, report).GetProperty("vanishing").GetBoolean());
            Assert.Equal(1, Stack(state).GetProperty("available").GetInt32()); // only a2
            await Task.Delay(5500);
            Assert.Contains(report, Paths(await app.StateAsync()));
            Assert.NotNull(app.Elements().WithId("dropstack.row:" + report));
            app.Screenshot("w_25-drop-stack-offline");
            Pick(app, fixture.At("Dest"));
            Assert.True(await app.CommandAsync("dropstack.copy-all"));
            await app.WaitUntilStateAsync("copied what is there", s => File.Exists(fixture.At("Dest/a2.txt")), Long);
            await QuietAsync(app);
            Assert.False(File.Exists(fixture.At("Dest/report.txt")));

            // plugged in again: present
            Directory.Move(moved, drives.At("Usb"));
            await app.WaitUntilStateAsync("present", s => Item(s, report).GetProperty("state").GetString() == "present", Long);
        }, env: env);
    }

    [Fact]
    public async Task TheCardCanBeSwitchedOffAndTheStackSurvivesARestart()
    {
        using var fixture = Files();
        using var userData = Fixture.Make(prefix: "se-userdata");
        string a1 = fixture.At("A/a1.txt"), b1 = fixture.At("B/b1.txt");
        await SuperExplorerApp.WithAppAsync(fixture.At("A"), async app =>
        {
            await DropOnCardAsync(app, a1, b1);
            await WaitForItemsAsync(app, a1, b1);
            await app.InvokeAsync("dropstack.keep");
            await app.WaitUntilStateAsync("keep", s => Stack(s).GetProperty("keep").GetBoolean());

            // View ▸ Drop Stack off: no card, nothing collects, the items stay saved
            Assert.True((await app.MenuAsync(["View", "Drop Stack"])).Performed);
            await app.WaitUntilStateAsync("hidden", s => Stack(s).GetProperty("hidden").GetBoolean());
            await app.WaitUntilAsync("the card is gone", els => els.WithId("dropstack.fan") == null);
            Assert.False((await app.MenuAsync(["File", "Add to Drop Stack"], perform: false)).Enabled);
            var none = await DropOnCardAsync(app, fixture.At("A/a2.txt"));
            Assert.Equal(0, none.GetProperty("added").GetInt32());
            Assert.Equal(2, Paths(await app.StateAsync()).Count);
        }, userData: userData.Path);

        await SuperExplorerApp.WithAppAsync(fixture.At("A"), async app =>
        {
            var state = await app.WaitUntilStateAsync("restored", s => s.Features.ContainsKey("dropstack") && Paths(s).Count == 2, Long);
            Assert.True(Stack(state).GetProperty("hidden").GetBoolean()); // remembered
            Assert.True(Stack(state).GetProperty("keep").GetBoolean());
            Assert.Null(app.Elements().WithId("dropstack.fan"));
            Assert.True((await app.MenuAsync(["View", "Drop Stack"])).Performed);
            await app.WaitForElementAsync("dropstack.fan");
        }, userData: userData.Path);
    }

    [Fact]
    public async Task ADragFromAnotherProgramIsCollectedAndTheFanDragsTheStackOut()
    {
        using var fixture = Files();
        string a1 = fixture.At("A/a1.txt"), b1 = fixture.At("B/b1.txt");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            // a real OLE drag, as from an Explorer window, onto the card
            await app.DropFilesAsync([a1, b1], "dropstack.card");
            await WaitForItemsAsync(app, a1, b1);
            Assert.True(File.Exists(a1) && File.Exists(b1)); // collecting never touches a file

            // the real drag of the whole stack onto a folder of the list is the last act: it is modal
            var elements = await app.WaitUntilAsync("both are on screen",
                els => els.WithId("dropstack.fan") != null && els.WithId("entry:" + fixture.At("Other")) != null);
            var fan = elements.WithId("dropstack.fan")!.Bounds;
            var target = (await app.WaitUntilAsync("the folder row", els => els.WithId("entry:" + fixture.At("Other")) != null))
                .WithId("entry:" + fixture.At("Other"))!.Bounds;
            await app.DragAndDropAsync(fan.X + fan.Width / 2, fan.Y + fan.Height / 2, target.X + 44, target.Y + target.Height / 2);
            await app.WaitUntilStateAsync("both items arrived in the folder",
                s => File.Exists(fixture.At("Other/a1.txt")) && File.Exists(fixture.At("Other/b1.txt")), Long);
            var state = await app.StateAsync();
            Assert.Equal(2, state.Feature("dragdrop").GetProperty("started").GetInt32() >= 1 ? 2 : 0);
        });
    }

    private static List<string> Names(string folder) =>
        Directory.GetFileSystemEntries(folder).Select(p => System.IO.Path.GetFileName(p)).Order(StringComparer.OrdinalIgnoreCase).ToList();
}
