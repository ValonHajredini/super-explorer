using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_13 · Sidebar: favourites, drives, eject and disk space. Every drive, pin and share here is a fixture.</summary>
public class W13_SidebarTests
{
    private const long Gb = 1L << 30;

    private static List<(string Path, bool Missing)> Favorites(AppState state) =>
        state.Feature("favorites").GetProperty("items").EnumerateArray()
            .Select(i => (i.GetProperty("path").GetString()!, i.GetProperty("missing").GetBoolean())).ToList();

    private static Task WaitForFavoritesAsync(SuperExplorerApp app, params string[] paths) => app.WaitUntilStateAsync(
        "the favourites " + string.Join(", ", paths.Select(System.IO.Path.GetFileName)),
        s => s.Features.ContainsKey("favorites") && Favorites(s).Select(f => f.Path).SequenceEqual(paths));

    private static double Top(IReadOnlyList<UIElement> elements, string path) => elements.WithId("sidebar:" + path)!.Bounds.Y;

    /// <summary>The rows are on screen in this order, top to bottom.</summary>
    private static Task WaitForRowsAsync(SuperExplorerApp app, params string[] paths) => app.WaitUntilAsync(
        "the sidebar rows " + string.Join(", ", paths.Select(System.IO.Path.GetFileName)),
        els => paths.All(p => els.WithId("sidebar:" + p) != null)
            && paths.Select(p => Top(els, p)).SequenceEqual(paths.Select(p => Top(els, p)).Order()));

    [Fact]
    public async Task FavoritesAreImportedPinnedReorderedFollowedAndRemoved()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Alpha/a.txt"] = "a", ["Beta"] = Fixture.Dir, ["Gamma/g.txt"] = "g", ["Delta"] = Fixture.Dir,
        });
        using var home = Fixture.MakeHome();
        using var userData = Fixture.Make(prefix: "se-userdata");
        string alpha = fixture.At("Alpha"), beta = fixture.At("Beta"), gamma = fixture.At("Gamma"), delta = fixture.At("Delta");
        // what stands in for the Quick access pins
        fixture.Write("quick-access.txt", alpha + "\r\n" + beta + "\r\n");
        var env = new Dictionary<string, string> { ["SE_QUICK_ACCESS"] = fixture.At("quick-access.txt") };

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await WaitForFavoritesAsync(app, home.Path, alpha, beta);
            await WaitForRowsAsync(app, home.Path, alpha, beta);

            // pin with the command: the selected folder
            await app.SelectAsync("entry:" + gamma);
            Assert.True((await app.MenuAsync(["File", "Add to Sidebar"])).Performed);
            await WaitForFavoritesAsync(app, home.Path, alpha, beta, gamma);
            Assert.False((await app.MenuAsync(["File", "Add to Sidebar"], perform: false)).Enabled);

            // reorder by dragging a row onto the upper half of another, with the real mouse
            await WaitForRowsAsync(app, home.Path, alpha, beta, gamma);
            var elements = app.Elements();
            var from = elements.WithId("sidebar:" + gamma)!.Bounds;
            var to = elements.WithId("sidebar:" + alpha)!.Bounds;
            await app.DragAndDropAsync(from.X + 70, from.Y + from.Height / 2, to.X + 70, to.Y + to.Height / 4);
            await WaitForFavoritesAsync(app, home.Path, gamma, alpha, beta);
            await WaitForRowsAsync(app, home.Path, gamma, alpha, beta);

            // drag from another program pins the folder where it is dropped; a file in the same drag is left out
            var effect = await app.DropFilesAsync([delta, fixture.At("quick-access.txt")], "sidebar:" + alpha, down: 0.15); // the edge of a row pins; its middle drops INTO the folder (w_12)
            await WaitForFavoritesAsync(app, home.Path, gamma, delta, alpha, beta);
            Assert.Equal("Link", effect); // never "move": the source keeps its files
            await WaitForRowsAsync(app, home.Path, gamma, delta, alpha, beta);

            // remove with the right-click menu
            await app.WithInputAsync(async () =>
            {
                await app.RightClickAsync("sidebar:" + delta);
                await app.ClickAsync("sidebar.menu:remove");
            });
            await WaitForFavoritesAsync(app, home.Path, gamma, alpha, beta);

            // a pinned folder renamed, then moved, is still the same favourite
            Directory.Move(alpha, fixture.At("Renamed"));
            await WaitForFavoritesAsync(app, home.Path, gamma, fixture.At("Renamed"), beta);
            Directory.Move(fixture.At("Renamed"), fixture.At("Gamma/Moved"));
            await WaitForFavoritesAsync(app, home.Path, gamma, fixture.At("Gamma/Moved"), beta);
            await app.SelectAsync("sidebar:" + fixture.At("Gamma/Moved"));
            await app.WaitUntilStateAsync("the moved folder", s => s.Pane.Path == fixture.At("Gamma/Moved"));

            // one that is gone is greyed and offers Remove
            Directory.Delete(beta);
            await app.WaitUntilStateAsync("Beta missing", s => Favorites(s).Contains((beta, true)));
            app.Screenshot("w_13-missing-favorite");
            await app.ClickAsync("sidebar:" + beta);
            await app.WaitUntilAsync("the question", els => els.Any(e => e.Name == "Remove from Sidebar" && e.ControlType == "Button"));
            Assert.Equal(fixture.At("Gamma/Moved"), (await app.StateAsync()).Pane.Path);
            var button = app.Elements().First(e => e.Name == "Remove from Sidebar" && e.ControlType == "Button");
            await app.ClickAtAsync(button.Bounds.X + button.Bounds.Width / 2, button.Bounds.Y + button.Bounds.Height / 2);
            await WaitForFavoritesAsync(app, home.Path, gamma, fixture.At("Gamma/Moved"));

            // the command removes too
            Assert.True(await app.CommandAsync("favorites.remove"));
            await WaitForFavoritesAsync(app, home.Path, gamma);
        }, home: home.Path, userData: userData.Path, env: env);

        // our own list from now on: Quick access is not read again
        fixture.Write("quick-access.txt", delta + "\r\n");
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app => await WaitForFavoritesAsync(app, home.Path, gamma),
            home: home.Path, userData: userData.Path, env: env);
    }

    [Fact]
    public async Task DrivesComeAndGoEjectAndShowTheirRoom()
    {
        using var home = Fixture.MakeHome();
        using var drives = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Disk/.fixed"] = "", ["Disk/.capacity"] = $"{182 * Gb} {476 * Gb}", ["Disk/Projects"] = Fixture.Dir,
            ["Stick/.capacity"] = $"{3 * Gb} {16 * Gb}", ["Stick/Photos/a.jpg"] = "x",
            ["Card/.busy"] = "",
        });
        string disk = drives.At("Disk"), stick = drives.At("Stick"), card = drives.At("Card");
        await SuperExplorerApp.WithAppAsync(drives.At("Disk/Projects"), async app =>
        {
            await WaitForRowsAsync(app, card, disk, stick);
            var elements = await app.WaitUntilAsync("the disk card", els => els.Text("sidebar.disk-card.name") == "Disk");
            Assert.Equal("182 GB free of 476 GB", elements.Text("sidebar.disk-card.caption"));
            Assert.NotNull(elements.WithId("sidebar.disk-card.bar"));
            var used = (await app.StateAsync()).Feature("volumes").GetProperty("disk").GetProperty("used").GetDouble();
            Assert.Equal(1 - 182.0 / 476, used, 3);
            Assert.Null(elements.WithId("sidebar.eject:" + disk)); // a fixed disk has no eject button
            Assert.NotNull(elements.WithId("sidebar.eject:" + stick));
            Assert.False((await app.MenuAsync(["File", "Eject"], perform: false)).Enabled);
            app.Screenshot("w_13-sidebar");

            // Windows saying a device came or went is heard
            var before = (await app.StateAsync()).Feature("volumes").GetProperty("deviceChanges").GetInt32();
            await app.SendAsync("volumes.e2e-device-change");
            await app.WaitUntilStateAsync("the device message", s => s.Feature("volumes").GetProperty("deviceChanges").GetInt32() > before);

            // a drive plugged in and pulled out
            drives.MakeFolder("Backup");
            await app.WaitForElementAsync("sidebar:" + drives.At("Backup"));
            Directory.Delete(drives.At("Backup"));
            await app.WaitUntilAsync("Backup gone", els => els.WithId("sidebar:" + drives.At("Backup")) == null);

            // eject while a folder of the drive is shown: the pane leaves and lets go of the folder
            await app.SelectAsync("sidebar:" + stick);
            await app.WaitUntilAsync("the stick", els => els.EntryNames().Contains("Photos"));
            await app.InvokeAsync("entry:" + drives.At("Stick/Photos"));
            await app.WaitUntilAsync("Photos", els => els.EntryNames().SequenceEqual(["a.jpg"]));
            await app.WaitUntilAsync("its card", els => els.Text("sidebar.disk-card.caption") == "3 GB free of 16 GB");
            await app.ClickAsync("sidebar.eject:" + stick);
            await app.WaitUntilStateAsync("ejected", s =>
                s.Feature("volumes").GetProperty("ejects").EnumerateArray().Select(e => e.GetString()).SequenceEqual([stick]));
            await app.WaitUntilStateAsync("home", s => s.Pane.Path == home.Path);
            await app.WaitUntilAsync("the stick gone", els => els.WithId("sidebar:" + stick) == null);
            // a watched folder cannot have a folder above it renamed: this only works when the watch was released
            Directory.Move(stick, drives.At("Taken out"));

            // a drive in use says so and stays (the File menu's Eject)
            await app.SelectAsync("sidebar:" + card);
            await app.WaitUntilStateAsync("the card", s => s.Pane.Path == card);
            Assert.True((await app.MenuAsync(["File", "Eject"])).Performed);
            await app.WaitUntilAsync("the sentence", els => els.Any(e => e.Name == "“Card” couldn’t be ejected."));
            Assert.NotNull(app.Element("sidebar:" + card));
        }, home: home.Path, env: new Dictionary<string, string> { ["SE_VOLUMES_DIR"] = drives.Path });
    }

    [Fact]
    public async Task NetworkAndCloudFoldersAppearAndSectionsStayCollapsed()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Share/plan.txt"] = "x", ["OneDrive/doc.txt"] = "x", ["Links/Team files"] = Fixture.Dir,
        });
        using var home = Fixture.MakeHome();
        using var userData = Fixture.Make(prefix: "se-userdata");
        MakeShortcut(fixture.At("Links/Team files/target.lnk"), fixture.At("Share"));
        var env = new Dictionary<string, string>
        {
            ["SE_NETWORK_SHORTCUTS_DIR"] = fixture.At("Links"), ["SE_CLOUD_DIRS"] = fixture.At("OneDrive"),
        };
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("sidebar:" + fixture.At("OneDrive"));
            var row = await app.WaitForElementAsync("sidebar:" + fixture.At("Share"));
            Assert.Equal("Team files", row.Name);
            await app.SelectAsync("sidebar:" + fixture.At("Share"));
            await app.WaitUntilAsync("the share", els => els.EntryNames().SequenceEqual(["plan.txt"]));

            // pin it from its right-click menu
            await app.WithInputAsync(async () =>
            {
                await app.RightClickAsync("sidebar:" + fixture.At("OneDrive"));
                await app.ClickAsync("sidebar.menu:pin");
            });
            await app.WaitUntilStateAsync("OneDrive pinned", s => Favorites(s).Any(f => f.Path == fixture.At("OneDrive")));

            // collapse Favorites with a click on its header, Cloud through UI Automation
            // (an open section's bounds hold its rows too: its own line is at the top)
            var header = app.Element("sidebar.section:favorites")!.Bounds;
            await app.ClickAtAsync(header.X + 60, header.Y + 15);
            await app.WaitUntilStateAsync("Favorites closed", s => !IsExpanded(s, "favorites"));
            await app.WaitUntilAsync("its rows gone", els => els.WithId("sidebar:" + home.Path) == null);
            await app.CollapseAsync("sidebar.section:sidebar.cloud");
            await app.WaitUntilStateAsync("Cloud closed", s => !IsExpanded(s, "sidebar.cloud"));
        }, home: home.Path, userData: userData.Path, env: env);

        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            await app.WaitForElementAsync("sidebar:" + fixture.At("Share"));
            var state = await app.StateAsync();
            Assert.False(IsExpanded(state, "favorites"));
            Assert.False(IsExpanded(state, "sidebar.cloud"));
            Assert.True(IsExpanded(state, "sidebar.network"));
            Assert.Null(app.Element("sidebar:" + home.Path));
            await app.ExpandAsync("sidebar.section:favorites");
            await app.WaitForElementAsync("sidebar:" + home.Path);
        }, home: home.Path, userData: userData.Path, env: env);
    }

    private static bool IsExpanded(AppState state, string section) =>
        state.Feature("sidebar").GetProperty("sections").EnumerateArray()
            .First(s => s.GetProperty("id").GetString() == section).GetProperty("expanded").GetBoolean();

    private static void MakeShortcut(string path, string target)
    {
        dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell")!)!;
        var link = shell.CreateShortcut(path);
        link.TargetPath = target;
        link.Save();
    }
}
