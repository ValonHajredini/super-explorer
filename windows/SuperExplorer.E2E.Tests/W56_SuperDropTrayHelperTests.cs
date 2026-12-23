using System.Diagnostics;
using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_56 · receive files while Super Explorer is closed. The REAL executable in both roles (the app, and <c>--superdrop-helper</c>) over a shared folder that stands in
/// for the network. Nothing real is touched: the Run key is a file (<c>e2e-helper-run.json</c>), notifications are recorded, the tray menu is pressed through the
/// helper's pipe. Every helper is ended by the test, by its own process id.
/// </summary>
public class W56_SuperDropTrayHelperTests
{
    private const string Command = "--superdrop-helper";

    /// <summary>One computer's folders and the way to start it; ends every helper it started (by pipe, then by id).</summary>
    private sealed class Kit : IAsyncDisposable
    {
        private readonly List<Fixture> fixtures = [];
        public Fixture Network { get; }
        public Fixture Files { get; }
        public string HelperPipe { get; } = SuperDropHelperApp.NewPipeName();

        public Kit()
        {
            Network = SuperDropFixtures.Network();
            Files = Fixture.Make();
            fixtures.AddRange([Network, Files]);
        }

        public (Fixture UserData, Fixture Home) Folders(string name)
        {
            var data = Fixture.Make(prefix: "se-userdata");
            var home = Fixture.MakeHome();
            Directory.CreateDirectory(Path.Combine(home.Path, "Downloads"));
            fixtures.AddRange([data, home]);
            return (data, home);
        }

        public AppLaunch Launch(string name, Fixture data, Fixture home, bool withHelperPipe = true)
        {
            var launch = Computer(Network, Files, name, userData: data.Path) with { Home = home.Path };
            var env = new Dictionary<string, string>(launch.Env!);
            if (withHelperPipe) env["SE_SUPERDROP_HELPER_PIPE"] = HelperPipe;
            return launch with { Env = env };
        }

        public Task<SuperExplorerApp> App(string name, Fixture data, Fixture home, bool withHelperPipe = true) =>
            SuperExplorerApp.LaunchAsync(Files.Path, home.Path, data.Path, env: Launch(name, data, home, withHelperPipe).Env);

        public async ValueTask DisposeAsync()
        {
            try { await using var left = await SuperDropHelperApp.AttachAsync(HelperPipe, TimeSpan.FromMilliseconds(600)); }
            catch (E2EException) { }
            foreach (var fixture in fixtures) fixture.Delete();
        }
    }

    private static string RunFile(Fixture data) => Path.Combine(data.Path, "superdrop", "e2e-helper-run.json");
    private static string HelperLock(Fixture data) => Path.Combine(data.Path, "superdrop", "helper.lock");
    private static string AppLock(Fixture data) => Path.Combine(data.Path, "superdrop", "app.lock");
    private static string AnnouncingLock(Fixture data) => Path.Combine(data.Path, "superdrop", "announcing.lock");

    /// <summary>Is the lock free? Opening it with no sharing works only when nobody holds it (and lets go at once).</summary>
    private static bool IsFree(string path)
    {
        if (!File.Exists(path)) return true;
        for (var attempt = 0; attempt < 20; attempt++) // the system closes a dead process's handles a moment after it signals its end
        {
            try { using var f = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None); return true; }
            catch (IOException) { Thread.Sleep(100); }
        }
        return false;
    }

    private static JsonElement Background(JsonElement drop) => drop.GetProperty("background");

    private static async Task<string> TurnOn(SuperExplorerApp app)
    {
        await app.OpenMap();
        var id = (await app.Drop()).MyId();
        Assert.True(await app.CommandAsync("superdrop.background.on"));
        await app.WaitUntilStateAsync("the switch is on", s => Background(s.Feature("superdrop")).GetProperty("on").GetBoolean());
        return id;
    }

    private static async Task<int> HelperProcess(SuperDropHelperApp helper) => helper.ProcessId;

    private static string Quoted(string exe) => "\"" + exe + "\" " + Command;

    // ---- off until the person says yes

    [Fact]
    public async Task OffByDefaultNoProcessNoValueNoLockAndOneLineOnTheMapThatCanBeDismissed()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        await using var app = await kit.App("Anna-PC", data, home);
        await app.OpenMap();
        var drop = await app.Drop();
        var background = Background(drop);
        Assert.False(background.GetProperty("on").GetBoolean());
        Assert.Equal(JsonValueKind.Null, background.GetProperty("runValue").ValueKind);
        Assert.False(background.GetProperty("helperRunning").GetBoolean());
        Assert.False(File.Exists(RunFile(data)));
        Assert.True(IsFree(HelperLock(data)));
        Assert.True(background.GetProperty("line").GetBoolean());
        // the map shows one notice at a time, most urgent first (the notification permission, the new network…): send those away until ours is up
        for (var i = 0; i < 8; i++)
        {
            var now = app.Elements();
            if (now.WithId("superdrop.background-line.turn-on") != null) break;
            var other = now.FirstOrDefault(e => e.Id is { } id && id.StartsWith("superdrop.", StringComparison.Ordinal) && id.EndsWith(".dismiss", StringComparison.Ordinal));
            if (other?.Id is { } dismiss) { await app.ClickAsync(dismiss); await Task.Delay(300); }
            else await Task.Delay(300);
        }
        var elements = await app.WaitUntilAsync("the line", e => e.WithId("superdrop.background-line.turn-on") != null);
        Assert.NotNull(elements.WithId("superdrop.background-line.turn-on"));
        app.Screenshot("w_56-line");
        await Assert.ThrowsAsync<E2EException>(() => SuperDropHelperApp.AttachAsync(kit.HelperPipe, TimeSpan.FromMilliseconds(700)));

        // the line can be sent away, and then it stays away
        await app.ClickAsync("superdrop.background-line.dismiss");
        await app.WaitUntilStateAsync("dismissed", s => Background(s.Feature("superdrop")).GetProperty("lineDismissed").GetBoolean());
        Assert.False(Background(await app.Drop()).GetProperty("on").GetBoolean());
        Assert.False(File.Exists(RunFile(data)));
        await app.QuitAsync();
        Assert.True(IsFree(HelperLock(data)));
        Assert.False(File.Exists(RunFile(data)));
        await Assert.ThrowsAsync<E2EException>(() => SuperDropHelperApp.AttachAsync(kit.HelperPipe, TimeSpan.FromMilliseconds(700)));
    }

    // ---- the app closes, the helper receives after its menu's Accept

    [Fact]
    public async Task AppClosedTheHelperTakesOverReceivesAfterAcceptInItsMenuAndTheAppComingBackHandsTheNetworkBackWithTheSameId()
    {
        await using var kit = new Kit();
        var (dataA, homeA) = kit.Folders("A");
        var (dataB, homeB) = kit.Folders("B");
        var sent = Path.Combine(kit.Files.Path, "report.txt");
        File.WriteAllText(sent, "hello from Bob");
        await using var b = await kit.App("Bob-PC", dataB, homeB, withHelperPipe: false);
        await b.OpenMap();

        string idA;
        var app = await kit.App("Anna-PC", dataA, homeA);
        try
        {
            idA = await TurnOn(app);
            var run = File.ReadAllText(RunFile(dataA));
            Assert.Contains(Command, run);
            Assert.Contains("SuperExplorer.exe", run, StringComparison.OrdinalIgnoreCase);
            await b.SeesExactly("Anna-PC");
        }
        finally { await app.QuitAsync(); }

        // the app closed with the switch on: the helper took over (started by the app, found by the pipe the test gave it)
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        var first = await helper.WaitUntilAsync("announcing", s => s.GetProperty("network").GetString() == "announcing");
        Assert.Equal("active", first.GetProperty("role").GetString());
        Assert.Equal(idA, first.GetProperty("id").GetString()); // one computer, one ID
        Assert.True(first.GetProperty("tray").GetProperty("shown").GetBoolean());
        Assert.False(first.GetProperty("tray").GetProperty("dot").GetBoolean());
        Assert.True(first.GetProperty("locks").GetProperty("announcing").GetBoolean());
        Assert.True(first.GetProperty("locks").GetProperty("helper").GetBoolean());
        Assert.False(first.GetProperty("locks").GetProperty("app").GetBoolean());
        Assert.Equal("recording", first.GetProperty("notifier").GetString());
        await b.SeesExactly("Anna-PC");

        // Bob sends to Anna, whose app is closed
        await b.ClickAsync("superdrop.peer:" + idA);
        File.WriteAllText(Path.Combine(b.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { sent } }));
        Assert.True(await b.CommandAsync("superdrop.send-files"));
        var asked = await helper.WaitUntilAsync("a question waits", s => s.GetProperty("questions").GetArrayLength() == 1);
        var question = asked.GetProperty("questions")[0];
        var transfer = question.GetProperty("id").GetString()!;
        Assert.Equal("Bob-PC", question.GetProperty("from").GetString());
        asked = await helper.WaitUntilAsync("the dot", t => t.GetProperty("tray").GetProperty("dot").GetBoolean());
        Assert.Contains("1 question", asked.GetProperty("tray").GetProperty("tooltip").GetString());
        var menu = await helper.MenuAsync();
        var lines = menu.EnumerateArray().Select(l => l.GetProperty("id").GetString()!).ToList();
        Assert.Contains("accept:" + transfer, lines);
        Assert.Contains("decline:" + transfer, lines);
        Assert.Contains("open-app", lines);
        Assert.Contains("turn-off", lines);
        Assert.Contains(transfer, asked.GetProperty("notifications").GetProperty("questions").EnumerateArray().Select(x => x.GetString()));

        await helper.PressAsync("accept:" + transfer);
        var saved = await helper.WaitUntilAsync("saved", s => s.GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(20));
        var landed = Path.Combine(homeA.Path, "Downloads", "report.txt");
        Assert.True(File.Exists(landed));
        Assert.Equal("hello from Bob", File.ReadAllText(landed));
        Assert.False(saved.GetProperty("tray").GetProperty("dot").GetBoolean());
        Assert.Contains(saved.GetProperty("history").EnumerateArray(), h => h.GetProperty("outcome").GetString() == "received");
        Assert.True(File.Exists(Path.Combine(dataA.Path, "settings", "superdrop-history-helper.json"))); // a history file of its own
        Assert.False(File.Exists(Path.Combine(dataA.Path, "settings", "superdrop-history.json")));
        Assert.Contains("arrived", saved.GetProperty("notifications").GetProperty("outcomes")[0].GetString());

        // the app comes back: the helper stops announcing BEFORE it lets go, the app announces, one computer, one ID, one record
        var again = await kit.App("Anna-PC", dataA, homeA);
        try
        {
            await again.OpenMap();
            Assert.Equal(idA, (await again.Drop()).MyId());
            var quiet = await helper.WaitUntilAsync("idle", s => s.GetProperty("role").GetString() == "idle" && s.GetProperty("network").GetString() == "stopped");
            Assert.False(quiet.GetProperty("locks").GetProperty("announcing").GetBoolean());
            Assert.True(quiet.GetProperty("locks").GetProperty("app").GetBoolean());
            Assert.True(quiet.GetProperty("tray").GetProperty("shown").GetBoolean()); // the helper still runs, quietly
            Assert.Single(Directory.GetFiles(kit.Network.Path, new SuperDropIdFile(idA).Name)); // exactly one announcement of this computer
            await b.SeesExactly("Anna-PC");
            Assert.Equal(0, Background(await again.Drop()).GetProperty("startedHelpers").GetInt32()); // it found one running and started none
            Assert.True((await again.Drop()).GetProperty("advertising").GetBoolean());
        }
        finally { await again.QuitAsync(); }
        await helper.WaitUntilAsync("active again", s => s.GetProperty("role").GetString() == "active" && s.GetProperty("network").GetString() == "announcing");
        Assert.Single(Directory.GetFiles(kit.Network.Path, new SuperDropIdFile(idA).Name));
    }

    /// <summary>The name of a computer's record in the shared folder: its compact ID and ".json".</summary>
    private readonly record struct SuperDropIdFile(string Id)
    {
        public string Name => Id.Replace("-", "").Replace(" ", "") + ".json";
    }

    // ---- turning it off

    [Fact]
    public async Task TurnOffInTheTrayMenuEndsTheHelperTurnsTheSwitchOffAndRemovesTheValue()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        var app = await kit.App("Anna-PC", data, home);
        try { await TurnOn(app); } finally { await app.QuitAsync(); }
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        await helper.WaitUntilAsync("announcing", s => s.GetProperty("network").GetString() == "announcing");
        Assert.True(File.Exists(RunFile(data)));
        await helper.PressAsync("turn-off");
        Assert.True(await helper.WaitForExitAsync(TimeSpan.FromSeconds(10)), "the helper ended");
        Assert.False(File.Exists(RunFile(data)));
        Assert.Contains("\"receiveWhenClosed\":false", File.ReadAllText(Path.Combine(data.Path, "settings", "superdrop-background.json")));
        Assert.True(IsFree(HelperLock(data)));
        Assert.True(IsFree(AnnouncingLock(data)));
        Assert.Empty(Directory.GetFiles(kit.Network.Path)); // nothing is announced any more
    }

    [Fact]
    public async Task TurningTheSwitchOffInTheAppEndsARunningHelperAndRemovesTheValue()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        var app = await kit.App("Anna-PC", data, home);
        try { await TurnOn(app); } finally { await app.QuitAsync(); }
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        await helper.WaitUntilAsync("announcing", s => s.GetProperty("network").GetString() == "announcing");

        var again = await kit.App("Anna-PC", data, home);
        try
        {
            await again.WaitUntilStateAsync("the switch is on, a helper runs", s => Background(s.Feature("superdrop")).GetProperty("helperRunning").GetBoolean());
            Assert.True(await again.CommandAsync("superdrop.background.off"));
            Assert.True(await helper.WaitForExitAsync(TimeSpan.FromSeconds(10)), "the helper left within a look of the signal");
            var background = Background(await again.Drop());
            Assert.False(background.GetProperty("on").GetBoolean());
            Assert.Equal(JsonValueKind.Null, background.GetProperty("runValue").ValueKind);
            Assert.False(File.Exists(RunFile(data)));
            Assert.False(background.GetProperty("helperRunning").GetBoolean());
        }
        finally { await again.QuitAsync(); }
        Assert.False(File.Exists(RunFile(data)));
        Assert.True(IsFree(HelperLock(data)));
    }

    // ---- crashes leave nothing behind, and never two helpers

    [Fact]
    public async Task ACrashOfTheHelperLeavesNoLockAndACrashOfTheAppLetsTheHelperTakeOver()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        var app = await kit.App("Anna-PC", data, home);
        string id;
        try { id = await TurnOn(app); } finally { await app.QuitAsync(); }
        var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        await helper.WaitUntilAsync("announcing", s => s.GetProperty("network").GetString() == "announcing");
        var pid = helper.ProcessId;

        // the helper is killed (no cleanup runs): its locks are free at once, the record is a dead process's
        using (var process = Process.GetProcessById(pid)) { process.Kill(); await process.WaitForExitAsync(); }
        Assert.True(IsFree(HelperLock(data)));
        Assert.True(IsFree(AnnouncingLock(data)));
        await helper.DisposeAsync();

        // the app opens: no wait for a helper that is not there, and it announces
        var second = await kit.App("Anna-PC", data, home);
        SuperDropHelperApp? next = null;
        try
        {
            await second.OpenMap();
            await second.WaitUntilStateAsync("announcing", s => s.Feature("superdrop").GetProperty("advertising").GetBoolean());
            var background = Background(await second.Drop());
            Assert.False(background.GetProperty("waitedForHelper").GetBoolean());
            Assert.Equal(1, background.GetProperty("startedHelpers").GetInt32()); // the value is there, no helper ran: the app started one
            next = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
            await next.WaitUntilAsync("idle while the app runs", s => s.GetProperty("role").GetString() == "idle");

            // the app is killed: the helper sees its lock go and takes over
            using (var process = Process.GetProcessById(second.ProcessId)) { process.Kill(); await process.WaitForExitAsync(); }
            Assert.True(IsFree(AppLock(data)));
            var taken = await next.WaitUntilAsync("active", s => s.GetProperty("role").GetString() == "active" && s.GetProperty("network").GetString() == "announcing");
            Assert.Equal(id, taken.GetProperty("id").GetString());
        }
        finally
        {
            try { await second.QuitAsync(); } catch (E2EException) { }
            if (next is not null) await next.DisposeAsync();
        }
        Assert.True(IsFree(HelperLock(data)));
        Assert.True(IsFree(AnnouncingLock(data)));
    }

    [Fact]
    public async Task NeverTwoHelpersASecondOneLeavesAtOnce()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        Directory.CreateDirectory(Path.Combine(data.Path, "settings"));
        File.WriteAllText(Path.Combine(data.Path, "settings", "superdrop-background.json"), "{\"receiveWhenClosed\":true}");
        var env = Computer(kit.Network, kit.Files, "Anna-PC", userData: data.Path).Env!;
        await using var one = await SuperDropHelperApp.LaunchAsync(data.Path, home.Path, env);
        var state = await one.WaitUntilAsync("looking", s => s.GetProperty("looks").GetInt32() > 0);
        Assert.Equal("waiting", state.GetProperty("network").GetString()); // no identity: the helper never makes one
        Assert.Contains("Open Super Explorer once", state.GetProperty("problem").GetString());
        Assert.False(File.Exists(Path.Combine(data.Path, "superdrop", "identity.json")));
        var ex = await Assert.ThrowsAsync<E2EException>(() => SuperDropHelperApp.LaunchAsync(data.Path, home.Path, env, TimeSpan.FromSeconds(10)));
        Assert.Contains("exit code 0", ex.Message);
        Assert.Equal(one.ProcessId, (await one.StateAsync()).GetProperty("pid").GetInt32());
        Assert.True((await one.StateAsync()).GetProperty("locks").GetProperty("helper").GetBoolean());
    }

    // ---- a stale value and another version

    [Fact]
    public async Task AnAppThatWasMovedReplacesTheStaleValueAndAHelperOfAnotherVersionEndsItself()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        Directory.CreateDirectory(Path.Combine(data.Path, "settings"));
        Directory.CreateDirectory(Path.Combine(data.Path, "superdrop"));
        File.WriteAllText(Path.Combine(data.Path, "settings", "superdrop-background.json"), "{\"receiveWhenClosed\":true}");
        File.WriteAllText(RunFile(data), JsonSerializer.Serialize(new { command = "\"D:\\Old place\\SuperExplorer.exe\" " + Command }));
        var app = await kit.App("Anna-PC", data, home);
        try
        {
            var value = Background(await app.Drop()).GetProperty("runValue").GetString()!;
            Assert.Equal(Quoted(AppLocator.AppPath()), value, ignoreCase: true);
            Assert.DoesNotContain("Old place", File.ReadAllText(RunFile(data)));
        }
        finally { await app.QuitAsync(); }
        // the app left with the switch on: a helper runs; "the build was replaced" ends it
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        await helper.PretendUpdatedAsync();
        Assert.True(await helper.WaitForExitAsync(TimeSpan.FromSeconds(10)));
        Assert.True(IsFree(HelperLock(data)));
        Assert.True(File.Exists(RunFile(data))); // the switch is still the person's: only turning it off removes the value
    }

    [Fact]
    public async Task WindowsRefusingTheValueKeepsTheSwitchOffAndSaysSo()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        await using var app = await kit.App("Anna-PC", data, home);
        await app.OpenMap();
        File.WriteAllText(RunFile(data) + ".fail", "");
        Assert.True(await app.CommandAsync("superdrop.background.on"));
        var background = Background((await app.WaitUntilStateAsync("a sentence", s => Background(s.Feature("superdrop")).GetProperty("problem").ValueKind == JsonValueKind.String)).Feature("superdrop"));
        Assert.False(background.GetProperty("on").GetBoolean());
        Assert.Contains("would not let Super Drop start", background.GetProperty("problem").GetString());
        Assert.False(File.Exists(RunFile(data)));
        Assert.True(IsFree(HelperLock(data)));
    }

    [Fact]
    public async Task TheUninstallersCleanUpRemovesTheValueAndAsksTheHelperToLeave()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders("A");
        var app = await kit.App("Anna-PC", data, home);
        try { await TurnOn(app); } finally { await app.QuitAsync(); }
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        await helper.WaitUntilAsync("announcing", s => s.GetProperty("network").GetString() == "announcing");
        Assert.True(File.Exists(RunFile(data)));

        // what the uninstaller runs: a second launch of the exe, with the same user data
        var env = Computer(kit.Network, kit.Files, "Anna-PC", userData: data.Path).Env!;
        var start = new ProcessStartInfo(AppLocator.AppPath(), "--remove-folder-handler") { UseShellExecute = false };
        foreach (var inherited in start.Environment.Keys.Where(k => k.StartsWith("SE_", StringComparison.OrdinalIgnoreCase)).ToList()) start.Environment.Remove(inherited);
        foreach (var (k, v) in env) start.Environment[k] = v;
        start.Environment["SE_E2E"] = "1";
        start.Environment["SE_USER_DATA"] = data.Path;
        start.Environment["SE_HOME"] = home.Path;
        using (var remover = Process.Start(start)!) { Assert.True(remover.WaitForExit(30000)); }

        Assert.False(File.Exists(RunFile(data)));
        Assert.True(await helper.WaitForExitAsync(TimeSpan.FromSeconds(10)), "the helper was asked to leave");
        Assert.True(IsFree(HelperLock(data)));
    }

    [Fact]
    public async Task AFileTheHelperIsReceivingSurvivesTheSenderQuittingAndArrivesWhole()
    {
        await using var kit = new Kit();
        var (dataA, homeA) = kit.Folders("A");
        var (dataB, homeB) = kit.Folders("B");
        var big = Path.Combine(kit.Files.Path, "big.bin");
        var payload = new byte[400 * 1024 * 1024];
        new Random(7).NextBytes(payload.AsSpan(0, 64 * 1024)); // not all zeros; the rest is cheap to make
        File.WriteAllBytes(big, payload);
        var expected = Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(payload));
        payload = [];

        var app = await kit.App("Anna-PC", dataA, homeA, withHelperPipe: true);
        string idA;
        try { idA = await TurnOn(app); } finally { await app.QuitAsync(); }
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        await helper.WaitUntilAsync("announcing", s => s.GetProperty("network").GetString() == "announcing");

        var bob = await kit.App("Bob-PC", dataB, homeB, withHelperPipe: false);
        string transfer;
        try
        {
            await bob.OpenMap();
            await bob.SeesExactly("Anna-PC");
            await bob.ClickAsync("superdrop.peer:" + idA);
            File.WriteAllText(Path.Combine(bob.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { big } }));
            Assert.True(await bob.CommandAsync("superdrop.send-files"));
            var asked = await helper.WaitUntilAsync("a question", s => s.GetProperty("questions").GetArrayLength() == 1);
            transfer = asked.GetProperty("questions")[0].GetProperty("id").GetString()!;
            await helper.PressAsync("accept:" + transfer);
            await helper.WaitUntilAsync("some of it arrived", s => s.GetProperty("incoming").EnumerateArray().Any(t => t.GetProperty("bytes").GetInt64() > 20 * 1024 * 1024
                && t.GetProperty("state").GetString() != "saved"), TimeSpan.FromSeconds(60));
        }
        finally { await bob.QuitAsync(); } // the sender goes away in the middle: both sides pause

        var paused = await helper.WaitUntilAsync("the transfer is paused, not lost", t => t.GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() is "paused" or "nocontact"), TimeSpan.FromSeconds(30));
        Assert.DoesNotContain(paused.GetProperty("incoming").EnumerateArray(), i => i.GetProperty("state").GetString() == "saved");
        var bob2 = await kit.App("Bob-PC", dataB, homeB, withHelperPipe: false); // the sender is back: it continues where it stopped
        try
        {
            await bob2.OpenMap();
            await helper.WaitUntilAsync("it arrived", s => s.GetProperty("incoming").EnumerateArray().Any(t => t.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(120));
        }
        finally { await bob2.QuitAsync(); }
        var landed = Path.Combine(homeA.Path, "Downloads", "big.bin");
        Assert.True(File.Exists(landed));
        Assert.Equal(expected, Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(landed))));
        Assert.True(File.Exists(Path.Combine(dataA.Path, "superdrop", "helper-state", "staging.json")) || Directory.Exists(Path.Combine(dataA.Path, "superdrop", "helper-state"))); // its own records, never the app's
    }
}
