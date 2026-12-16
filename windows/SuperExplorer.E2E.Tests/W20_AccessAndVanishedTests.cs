using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_20 · Folders you can't open say why, and folders that vanish are followed. Fixture folders only.</summary>
public class W20_AccessAndVanishedTests
{
    private static PaneSnapshot Pane(AppState s) => s.Pane;

    /// <summary>Denies the current user the right to list <paramref name="folder"/> through a real ACL; the returned action puts it back.</summary>
    private static Action Deny(string folder)
    {
        var user = WindowsIdentity.GetCurrent().User!;
        var rule = new FileSystemAccessRule(user, FileSystemRights.ListDirectory | FileSystemRights.ReadData, AccessControlType.Deny);
        var info = new DirectoryInfo(folder);
        var security = info.GetAccessControl();
        security.AddAccessRule(rule);
        info.SetAccessControl(security);
        return () =>
        {
            var restore = info.GetAccessControl();
            restore.RemoveAccessRule(rule);
            info.SetAccessControl(restore);
        };
    }

    private static JsonElement Vanished(AppState s) => s.Feature("vanished");

    [Fact]
    public async Task ADeniedFolderSaysSoOffersRetriesAndTheListComesBackWhenAllowed()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Secret/plans.txt"] = "x", ["Open/a.txt"] = "a" });
        var restore = Deny(fixture.At("Secret"));
        try
        {
            await SuperExplorerApp.WithAppAsync(fixture.Path, async app =>
            {
                await app.WaitUntilAsync("the folders", e => e.WithId("entry:" + fixture.At("Secret")) != null);
                await app.InvokeAsync("entry:" + fixture.At("Secret"));
                var elements = await app.WaitUntilAsync("the sentence", e => e.WithId("pane.message") != null);
                Assert.Equal("You don’t have permission to open “Secret”.", elements.Text("pane.message"));
                Assert.NotNull(elements.WithId("access.retry"));
                Assert.NotNull(elements.WithId("access.retry-admin"));
                var screens = (await app.StateAsync()).Feature("access").GetProperty("screens");
                Assert.Equal("Denied", screens[0].GetProperty("kind").GetString());
                Assert.True(screens[0].GetProperty("canRetryAsAdministrator").GetBoolean());
                app.Screenshot("w_20-access-denied");

                // the button only ever asks (under test: the log says it would have started the elevated copy); it is never automatic
                var asked = (await app.StateAsync()).Feature("access").GetProperty("adminAsked").GetInt32();
                Assert.Equal(0, asked);
                await app.InvokeAsync("access.retry-admin");
                await app.WaitUntilStateAsync("the request", s => s.Feature("access").GetProperty("adminAsked").GetInt32() == 1);
                Assert.Contains(app.LogLines(), l => l.EndsWith("elevate " + fixture.At("Secret")));

                // still denied: trying again says the same, and the folder is still not shown
                await app.InvokeAsync("access.retry");
                var again = await app.WaitUntilAsync("the same sentence again", e => e.Text("pane.message") == "You don’t have permission to open “Secret”.");
                Assert.Equal("You don’t have permission to open “Secret”.", again.Text("pane.message"));

                restore();
                restore = () => { };
                await app.InvokeAsync("access.retry");
                await app.WaitUntilAsync("the list", e => e.WithId("entry:" + fixture.At("Secret/plans.txt")) != null);
            });
        }
        finally { restore(); }
    }

    [Fact]
    public async Task AFolderThatDoesNotExistSaysSoWithoutAnAdministratorButton()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Here/a.txt"] = "a" });
        // settle long: this test is about the sentence, the pane must still be on the folder
        await SuperExplorerApp.WithAppAsync(fixture.At("Here"), async app =>
        {
            await app.WaitUntilAsync("the folder", e => e.WithId("entry:" + fixture.At("Here/a.txt")) != null);
            Directory.Delete(fixture.At("Here"), true);
            var elements = await app.WaitUntilAsync("the sentence", e => e.WithId("pane.message") != null, TimeSpan.FromSeconds(5));
            Assert.Equal("“Here” no longer exists.", elements.Text("pane.message"));
            Assert.Null(elements.WithId("access.retry-admin")); // hidden: it cannot help
        }, env: new Dictionary<string, string> { ["SE_VANISHED_SETTLE_MS"] = "60000" });
    }

    [Fact]
    public async Task ADeletedFolderMovesThePaneToItsNearestParentWithANotice()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/api/src/deep.txt"] = "x", ["Work/keep.txt"] = "k" });
        await SuperExplorerApp.WithAppAsync(fixture.At("Work/api/src"), async app =>
        {
            await app.WaitUntilAsync("the folder", e => e.WithId("entry:" + fixture.At("Work/api/src/deep.txt")) != null);
            Directory.Delete(fixture.At("Work/api"), true);
            var state = await app.WaitUntilStateAsync("the pane stepped up", s => Pane(s).Path == fixture.At("Work") && Pane(s).LoadState == "loaded"
                && Vanished(s).GetProperty("noticeOnScreen").ValueKind == JsonValueKind.String, TimeSpan.FromSeconds(6));
            Assert.Equal("“api” was moved or deleted", Vanished(state).GetProperty("noticeOnScreen").GetString());
            Assert.Equal(1, Vanished(state).GetProperty("steps").GetInt32());
            Assert.DoesNotContain(fixture.At("Work/api"), Pane(state).History, StringComparer.OrdinalIgnoreCase); // Back never leads into it
            await app.WaitUntilAsync("the notice", e => e.WithId("vanished.notice") != null);
            app.Screenshot("w_20-vanished-notice");
        });
    }

    [Fact]
    public async Task ARenamedFolderIsFollowedByFileIdAndTheSelectionComesWithIt()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/api/a.txt"] = "a", ["Work/api/b.txt"] = "b" });
        await SuperExplorerApp.WithAppAsync(fixture.At("Work/api"), async app =>
        {
            await app.WaitUntilAsync("the files", e => e.WithId("entry:" + fixture.At("Work/api/b.txt")) != null);
            await app.SelectAsync("entry:" + fixture.At("Work/api/b.txt"));
            await app.WaitUntilStateAsync("who the folder is is known",
                s => Vanished(s).GetProperty("identified").EnumerateArray().Any(p => string.Equals(p.GetString(), fixture.At("Work/api"), StringComparison.OrdinalIgnoreCase)));
            Directory.Move(fixture.At("Work/api"), fixture.At("Work/server"));
            var state = await app.WaitUntilStateAsync("followed", s => Pane(s).Path == fixture.At("Work/server") && Pane(s).LoadState == "loaded"
                && Vanished(s).GetProperty("noticeOnScreen").ValueKind == JsonValueKind.String, TimeSpan.FromSeconds(6));
            Assert.Equal("Followed “api” to “server”", Vanished(state).GetProperty("noticeOnScreen").GetString());
            Assert.Equal(["b.txt"], Pane(state).SelectedNames);
            Assert.Contains(fixture.At("Work/server"), Pane(state).History, StringComparer.OrdinalIgnoreCase);
            await app.WaitUntilAsync("the rows", e => e.WithId("entry:" + fixture.At("Work/server/a.txt")) != null);
        });
    }

    [Fact]
    public async Task AFolderThatIsBackWithinTheSettleStays()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Work/site/index.html"] = "x" });
        await SuperExplorerApp.WithAppAsync(fixture.At("Work/site"), async app =>
        {
            await app.WaitUntilAsync("the folder", e => e.WithId("entry:" + fixture.At("Work/site/index.html")) != null);
            // an atomic save: the folder is replaced by another one at the same path
            Directory.Move(fixture.At("Work/site"), fixture.At("Work/site.old"));
            await app.WaitUntilStateAsync("it is seen to be gone", s => Pane(s).LoadState == "failed", TimeSpan.FromSeconds(4));
            Directory.CreateDirectory(fixture.At("Work/site"));
            File.WriteAllText(fixture.At("Work/site/new.html"), "y");
            var state = await app.WaitUntilStateAsync("it lists again", s => Pane(s).Path == fixture.At("Work/site") && Pane(s).LoadState == "loaded", TimeSpan.FromSeconds(8));
            await app.WaitUntilAsync("the new folder's file", e => e.WithId("entry:" + fixture.At("Work/site/new.html")) != null);
            state = await app.StateAsync();
            Assert.Equal(0, Vanished(state).GetProperty("steps").GetInt32());
            Assert.Equal(0, Vanished(state).GetProperty("notices").GetArrayLength());
        }, env: new Dictionary<string, string> { ["SE_VANISHED_SETTLE_MS"] = "4000" });
    }

    [Fact]
    public async Task ALostDriveSendsThePaneHome()
    {
        using var drives = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Card/DCIM/photo.jpg"] = "x" });
        using var home = Fixture.MakeHome();
        await SuperExplorerApp.WithAppAsync(drives.At("Card/DCIM"), async app =>
        {
            await app.WaitUntilAsync("the card", e => e.WithId("entry:" + drives.At("Card/DCIM/photo.jpg")) != null);
            Directory.Delete(drives.At("Card"), true); // taken out
            var state = await app.WaitUntilStateAsync("home", s => Pane(s).Path == app.Home && Pane(s).LoadState == "loaded"
                && Vanished(s).GetProperty("noticeOnScreen").ValueKind == JsonValueKind.String, TimeSpan.FromSeconds(6));
            Assert.Equal("“DCIM” was moved or deleted", Vanished(state).GetProperty("noticeOnScreen").GetString());
        }, home: home.Path, env: new Dictionary<string, string> { ["SE_VOLUMES_DIR"] = drives.Path });
    }
}
