using System.Text.Json;
using System.Text.RegularExpressions;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_55 · Super Drop: "Don't see a computer?" with real sentences and fixes, and connecting by address between two copies that cannot see each other.</summary>
public class W55_SuperDropWhyAndConnectTests
{
    [Fact]
    public async Task TheChecklistNamesTheProblemAndOffersOneFix()
    {
        using var network = Network();
        using var files = Fixture.Make();
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, files, "Anna-PC")]);
        var app = group[0];
        await app.OpenMap();
        File.WriteAllText(Path.Combine(app.UserData, "e2e-superdrop-facts.json"), JsonSerializer.Serialize(new { firewallRuleBlocks = true }));
        await app.InvokeAsync("superdrop.why");
        var state = await app.WaitUntilStateAsync("the checks", s => s.Feature("superdrop").GetProperty("why").GetProperty("checks").GetArrayLength() >= 6, TimeSpan.FromSeconds(20));
        var checks = state.Feature("superdrop").GetProperty("why").GetProperty("checks").EnumerateArray().ToList();
        var problem = Assert.Single(checks, c => c.GetProperty("status").GetString() == "problem");
        Assert.Contains("firewall", problem.GetProperty("id").GetString());
        Assert.Equal("OpenFirewallSettings", problem.GetProperty("fix").GetString());
        // later checks that depend on this one say so instead of guessing
        var els = await app.WaitUntilAsync("the fix button", e => e.WithId("superdrop.why.fix:firewall") != null);
        app.Screenshot("w_55-why");
        await app.InvokeAsync("superdrop.why.fix:firewall");
        var after = await app.WaitUntilStateAsync("fix recorded", s => s.Feature("superdrop").GetProperty("why").GetProperty("fixes").GetArrayLength() == 1);
        Assert.Equal("OpenFirewallSettings", after.Feature("superdrop").GetProperty("why").GetProperty("fixes")[0].GetString()); // recorded, never opened, under e2e
    }

    [Fact]
    public async Task ConnectByAddressPutsAComputerOnTheMapThatBonjourCannotSee()
    {
        using var networkA = Network();
        using var networkB = Network();
        using var a = Fixture.Make();
        using var b = Fixture.Make();
        await using var group = await SuperExplorerApp.LaunchManyAsync([Computer(networkA, a, "Anna-PC"), Computer(networkB, b, "Office-PC")]);
        var anna = group[0];
        var office = group[1];
        await anna.OpenMap();
        await office.OpenMap();
        var officeId = (await office.Drop()).MyId();
        var address = await office.WaitUntilAsync("its address", e => e.Where(x => x.Id == "superdrop.me.address" || x.Id?.StartsWith("superdrop.me.address") == true).Any(x => Regex.IsMatch(x.Name ?? "", @"127\.0\.0\.1:\d+")));
        var typed = Regex.Match(address.First(x => x.Id?.StartsWith("superdrop.me.address") == true).Name!, @"127\.0\.0\.1:\d+").Value;

        async Task<string> Connect(string text)
        {
            File.WriteAllText(Path.Combine(anna.UserData, "e2e-superdrop-connect.json"), JsonSerializer.Serialize(new { address = text }));
            var answer = await anna.SendAsync("superdrop.test.connect-to");
            return answer.GetString() ?? "";
        }

        Assert.Contains("isn’t an address", await Connect("not an address at all"));
        Assert.Contains("Nothing answered", await Connect("127.0.0.1:9"));
        await anna.SeesExactly();

        var said = await Connect(typed);
        Assert.True(said.Contains("ok"), said + "\n" + (await office.StateAsync()).Feature("superdrop").GetProperty("engine").ToString() + "\n" + office.LogTail(30));
        var state = await anna.WaitUntilStateAsync("on the map", s => s.Feature("superdrop").GetProperty("peers").EnumerateArray().Any(p => p.GetProperty("id").GetString() == officeId), TimeSpan.FromSeconds(20));
        var peer = state.Feature("superdrop").GetProperty("peers").EnumerateArray().First(p => p.GetProperty("id").GetString() == officeId);
        Assert.Contains("Added by address", peer.GetProperty("subtitle").GetString());
        await anna.WaitForElementAsync("superdrop.peer:" + officeId);
        anna.Screenshot("w_55-added-by-address");

        // and a file goes through it, over the real line
        a.Write("Note.txt", "hello over a typed address");
        File.WriteAllText(Path.Combine(anna.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { a.At("Note.txt") } }));
        await anna.InvokeAsync("superdrop.peer:" + officeId);
        await anna.CommandAsync("superdrop.send-files");
        await office.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
    }
}
