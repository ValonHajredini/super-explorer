using System.Security.AccessControl;
using System.Security.Principal;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_02 · Open the app and browse your folders.</summary>
public class W02_BrowseFoldersTests
{
    private static Fixture MakeFolders()
    {
        var fixture = Fixture.Make(new Dictionary<string, Fixture.Item>
        {
            ["Alpha/inner.txt"] = "x",
            ["Beta"] = Fixture.Dir,
            ["file10.txt"] = "ten",
            ["file2.txt"] = "two",
            ["notes.md"] = "# notes",
            ["picture.png"] = Fixture.Bytes(200_000),
            ["report.pdf"] = Fixture.Bytes(5000),
            ["secret.txt"] = "hidden",
        });
        fixture.Hide("secret.txt");
        return fixture;
    }

    private static readonly string[] Shown = ["Alpha", "Beta", "file2.txt", "file10.txt", "notes.md", "picture.png", "report.pdf"];

    private static bool Lists(IReadOnlyList<UIElement> elements, params string[] names) => elements.EntryNames().SequenceEqual(names);

    [Fact]
    public async Task BrowsesAFixtureFolder()
    {
        using var fixture = MakeFolders();
        using var home = Fixture.MakeHome();
        using var drives = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Stick/Photos/a.jpg"] = "x" });
        await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
        {
            var elements = await app.WaitUntilAsync("the seven items in Explorer's order", e => Lists(e, Shown));
            Assert.Equal("7 items", elements.Text("status.item-count"));
            Assert.All(["column:name", "column:date", "column:kind", "column:size"], id => Assert.NotNull(elements.WithId(id)));
            Assert.All(new[] { "Desktop", "Documents", "Downloads" }, name => Assert.NotNull(elements.WithId("sidebar:" + home.At(name))));
            app.Screenshot("w_02-browse");

            // hidden items: View ▸ Hidden items, with the mouse
            await ChooseHiddenItemsAsync(app, "entry:" + fixture.At("secret.txt"));
            elements = await app.WaitUntilAsync("the hidden file", e => e.WithId("entry:" + fixture.At("secret.txt")) != null);
            Assert.Equal("8 items", elements.Text("status.item-count"));

            // a folder opens; a file goes to its app (under test: into the log)
            await app.DoubleClickAsync("entry:" + fixture.At("Alpha"));
            await app.WaitUntilAsync("Alpha's content", e => Lists(e, "inner.txt"));
            await app.WithInputAsync(async () =>
            {
                await app.ClickAsync("entry:" + fixture.At("Alpha/inner.txt"));
                await app.KeyAsync("enter");
            });
            await app.WaitUntilAsync("inner.txt opened", _ => app.LogLines().Contains("open " + fixture.At("Alpha/inner.txt")));

            // the sidebar navigates
            await app.ClickAsync("sidebar:" + home.Path);
            await app.WaitUntilAsync("the home folder", e => Lists(e, "Desktop", "Documents", "Downloads"));

            // a drive, a folder on it, and the same sidebar row again (its highlight was taken away in between)
            await app.SelectAsync("sidebar:" + drives.At("Stick"));
            await app.WaitUntilAsync("the drive", e => Lists(e, "Photos"));
            await app.InvokeAsync("entry:" + drives.At("Stick/Photos"));
            await app.WaitUntilAsync("Photos", e => Lists(e, "a.jpg"));
            await app.SelectAsync("sidebar:" + drives.At("Stick"));
            await app.WaitUntilAsync("the drive again", e => Lists(e, "Photos"));
        }, home: home.Path, env: new Dictionary<string, string> { ["SE_VOLUMES_DIR"] = drives.Path });
    }

    /// <summary>
    /// View ▸ Hidden items with real clicks. The developer's machine is in use and an open menu closes at the first thing that
    /// happens outside it (seen once), so a choice that did not arrive is made again. It is only made again while
    /// <paramref name="shows"/> is still missing: the line is a switch.
    /// </summary>
    private static async Task ChooseHiddenItemsAsync(SuperExplorerApp app, string shows)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                await app.WithInputAsync(async () =>
                {
                    await app.ClickAsync("menu.view");
                    await app.ClickAsync("command:view.toggle-hidden");
                });
                await app.WaitUntilAsync("the hidden file", e => e.WithId(shows) != null, TimeSpan.FromSeconds(4));
                return;
            }
            catch (E2EException) when (attempt < 3)
            {
                if (app.Elements().WithId(shows) != null) return;
                await app.KeyAsync("escape"); // a menu that stayed open would be closed by the next click on its title
            }
        }
    }

    [Fact]
    public async Task AFolderThatCannotBeReadSaysSo()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Locked"] = Fixture.Dir });
        var locked = new DirectoryInfo(fixture.At("Locked"));
        var deny = new FileSystemAccessRule(
            WindowsIdentity.GetCurrent().User!, FileSystemRights.ListDirectory, AccessControlType.Deny);
        var security = locked.GetAccessControl();
        security.AddAccessRule(deny);
        locked.SetAccessControl(security);
        try
        {
            await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
            {
                await app.InvokeAsync("entry:" + fixture.At("Locked"));
                var elements = await app.WaitUntilAsync("the sentence", e => e.WithId("pane.message") != null);
                Assert.Equal("You don’t have permission to open “Locked”.", elements.Text("pane.message"));
                app.Screenshot("w_02-unreadable");
            });
        }
        finally
        {
            security.RemoveAccessRule(deny);
            locked.SetAccessControl(security);
        }
    }
}
