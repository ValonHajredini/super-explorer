using System.Security.Cryptography;
using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_49 · Super Drop: a transfer that stops (the other side quits) waits and goes on from where it stopped when that computer is back; after the limit it says "No contact".</summary>
public class W49_SuperDropResumeTests
{
    private static string Sha(string path) { using var s = File.OpenRead(path); return Convert.ToHexString(SHA256.HashData(s)); }

    /// <summary>The line of the transfer's row in the transfers list (a computer that is away is gone from the map, so its row is where the transfer shows).</summary>
    private static async Task<string> RowLine(SuperExplorerApp app) =>
        (await app.StateAsync()).Feature("transfers").GetProperty("external").EnumerateArray().Select(r => r.GetProperty("line").GetString() ?? "").FirstOrDefault() ?? "";

    private static async Task StatusIs(SuperExplorerApp app, string prefix, int seconds)
    {
        var end = DateTime.UtcNow.AddSeconds(seconds);
        var line = "";
        while (DateTime.UtcNow < end)
        {
            line = await RowLine(app);
            if (line.StartsWith(prefix)) return;
            await Task.Delay(300);
        }
        throw new E2EException($"the row said \"{line}\", not \"{prefix}…\": " + (await app.StateAsync()).Feature("transfers").GetProperty("external"));
    }

    private static async Task Coming(SuperExplorerApp receiver)
    {
        string last = "";
        for (var i = 0; i < 400; i++)
        {
            var s = (await receiver.StateAsync()).Feature("superdrop");
            last = s.GetProperty("incoming").ToString();
            if (s.GetProperty("incoming").EnumerateArray().Any(x => x.GetProperty("bytes").GetInt64() > 20_000_000)) return;
            await Task.Delay(150);
        }
        throw new E2EException("no bytes came: " + last);
    }

    [Fact]
    public async Task QuittingTheReceiverPausesAndComingBackContinuesWithTheSameBytes()
    {
        using var network = Network();
        using var a = Fixture.Make();
        using var b = Fixture.Make();
        using var homeB = Fixture.Make();
        using var userB = Fixture.Make();
        Directory.CreateDirectory(Path.Combine(homeB.Path, "Downloads"));
        var envB = Computer(network, b, "Office-PC").Env!;
        await using var sender = await SuperExplorerApp.LaunchAsync(a.Path, env: Computer(network, a, "Anna-PC").Env);
        var receiver = await SuperExplorerApp.LaunchAsync(b.Path, home: homeB.Path, userData: userB.Path, env: envB);
        try
        {
            await sender.OpenMap();
            await receiver.OpenMap();
            await sender.SeesExactly("Office-PC");
            var officeId = (await receiver.Drop()).MyId();

            var big = Path.Combine(a.Path, "Big.bin");
            using (var f = File.Create(big)) { f.SetLength(2L * 1024 * 1024 * 1024); f.Position = 1000; f.WriteByte(7); f.Position = f.Length - 5; f.WriteByte(9); }
            File.WriteAllText(Path.Combine(sender.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { big } }));
            await sender.InvokeAsync("superdrop.peer:" + officeId);
            await sender.CommandAsync("superdrop.send-files");
            await receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(30));
            await receiver.InvokeAsync("superdrop.question.map.accept");
            await Coming(receiver);
            await receiver.QuitAsync(); // quitting is a pause, never a cancel

            await StatusIs(sender, "Paused", 30);
            // the computer that went away stays on the map, grey, with the words (and "Looking for computers…" is not shown)
            var held = await sender.WaitUntilAsync("the computer stays", e => e.WithId("superdrop.status:" + officeId) is { } x && x.Name!.StartsWith("Paused"), TimeSpan.FromSeconds(20));
            Assert.Null(held.WithId("superdrop.empty"));
            sender.Screenshot("w_49-paused");
            Assert.Contains("Office-PC", await RowLine(sender));
            Assert.True(await sender.CommandAsync("transfers.show"));
            await sender.WaitForElementAsync("transfers.title:0");
            sender.Screenshot("w_49-paused-row");

            receiver = await SuperExplorerApp.LaunchAsync(b.Path, home: homeB.Path, userData: userB.Path, env: envB);
            await receiver.OpenMap();
            await receiver.WaitUntilStateAsync("saved after coming back", s => s.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(180));
            var landed = Path.Combine(homeB.Path, "Downloads", "Big.bin");
            Assert.Equal(new FileInfo(big).Length, new FileInfo(landed).Length);
            Assert.Equal(Sha(big), Sha(landed));
            await sender.WaitUntilStateAsync("sent", st => st.Feature("superdrop").GetProperty("outgoing").EnumerateArray().Any(o => o.GetProperty("state").GetString() == "sent"), TimeSpan.FromSeconds(60));
        }
        finally { await receiver.QuitAsync(); }
    }

    [Fact]
    public async Task AfterTheLimitItSaysNoContactAndRemoveEndsIt()
    {
        using var network = Network();
        using var a = Fixture.Make();
        using var b = Fixture.Make();
        using var homeB = Fixture.Make();
        using var userB = Fixture.Make();
        Directory.CreateDirectory(Path.Combine(homeB.Path, "Downloads"));
        var envB = Computer(network, b, "Office-PC").Env!;
        var envA = new Dictionary<string, string>(Computer(network, a, "Anna-PC").Env!) { ["SE_SUPERDROP_CONTACT_LIMIT_MS"] = "4000" };
        await using var sender = await SuperExplorerApp.LaunchAsync(a.Path, env: envA);
        var receiver = await SuperExplorerApp.LaunchAsync(b.Path, home: homeB.Path, userData: userB.Path, env: envB);
        try
        {
            await sender.OpenMap();
            await receiver.OpenMap();
            await sender.SeesExactly("Office-PC");
            var officeId = (await receiver.Drop()).MyId();
            var big = Path.Combine(a.Path, "Big.bin");
            using (var f = File.Create(big)) f.SetLength(2L * 1024 * 1024 * 1024);
            File.WriteAllText(Path.Combine(sender.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { big } }));
            await sender.InvokeAsync("superdrop.peer:" + officeId);
            await sender.CommandAsync("superdrop.send-files");
            await receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(30));
            await receiver.InvokeAsync("superdrop.question.map.accept");
            await Coming(receiver);
            await receiver.QuitAsync();

            await StatusIs(sender, "No contact", 60);
            Assert.Contains("24 hours", await RowLine(sender));
            Assert.True(await sender.CommandAsync("transfers.show"));
            var rows = await sender.WaitUntilAsync("Try again and Remove", e => e.Any(x => x.Id?.EndsWith(":Remove") == true));
            Assert.Contains(rows, x => x.Id?.EndsWith(":Try again") == true);
            sender.Screenshot("w_49-no-contact");
            await sender.InvokeAsync(rows.First(x => x.Id!.EndsWith(":Remove")).Id!);
            await sender.WaitUntilStateAsync("removed", st => st.Feature("transfers").GetProperty("external").GetArrayLength() == 0, TimeSpan.FromSeconds(20));
        }
        finally { await receiver.QuitAsync(); }
    }
}
