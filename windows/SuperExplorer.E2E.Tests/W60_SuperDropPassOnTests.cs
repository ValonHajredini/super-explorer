using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_60 · a computer out of reach is seen through another (the Mac's NB16, the part that carries): "Reached through NAME", the layout learns its distance, strangers are only counted.</summary>
public class W60_SuperDropPassOnTests
{
    [Fact]
    public async Task ACarlOutOfReachIsSeenThroughBobAndTheExchangeIsSwitchedOff()
    {
        await using var s = await FarRoom.StartAsync();
        var (a, b) = (s.A, s.B);
        Assert.False((await a.Drop()).PassOn().GetProperty("exchangeAvailable").GetBoolean());

        // Bob helps: Carl appears on Anna's map, grey, through Bob (one step)
        await s.HelpAsync(b, true);
        var seen = await a.WaitUntilStateAsync("Carl is reached through Bob", st => st.Feature("superdrop").Peer("Carl-PC") is { } p && p.GetProperty("reachedThrough").GetString() == "Bob-PC", TimeSpan.FromSeconds(90));
        var drop = seen.Feature("superdrop");
        var reached = drop.PassOn().GetProperty("reached").EnumerateArray().Single();
        Assert.Equal(s.Carl.Id, reached.GetProperty("id").GetString());
        Assert.Equal("Bob-PC", reached.GetProperty("via").GetString());
        Assert.Equal(1, reached.GetProperty("steps").GetInt32());
        Assert.False(drop.Peer("Carl-PC")!.Value.GetProperty("canSend").GetBoolean());
        Assert.DoesNotContain(s.Carl.Id, drop.Bt().GetProperty("known").EnumerateArray().Select(k => k.GetProperty("id").GetString()));   // Anna never heard Carl herself
        var tree = await a.WaitUntilAsync("the words", e => e.IdsWithPrefix("superdrop.reached").Count > 0);
        Assert.Equal("Reached through Bob-PC", tree.Text(tree.IdsWithPrefix("superdrop.reached")[0]));
        await a.TallAsync();
        a.Screenshot("w_60-reached-through");

        // Bob stops helping: the message goes out of date and Carl leaves the map again
        await s.HelpAsync(b, false);
        await a.WaitUntilStateAsync("Carl is grey again, no longer reached through anybody", st => st.Feature("superdrop").Peer("Carl-PC") is not { } p || (p.GetProperty("offline").GetBoolean() && p.GetProperty("reachedThrough").GetString() == ""), TimeSpan.FromSeconds(120));
    }

    [Fact]
    public async Task WithoutHelpNothingIsPassedOnAndAFarComputerNobodyTrustsIsOnlyCounted()
    {
        await using var s = await FarRoom.StartAsync(annaTrustsCarl: false);
        var (a, b) = (s.A, s.B);

        // help is off (the default): Bob says nothing, however long Anna listens (judged in readings, not seconds)
        await a.SampledAsync(s.Bob.Id, 25);
        var quiet = (await a.Drop()).PassOn();
        Assert.False(quiet.GetProperty("helpOn").GetBoolean());
        Assert.Equal(0, quiet.GetProperty("carrier").GetProperty("nearHeard").GetInt32());
        Assert.Equal(0, (await b.Drop()).PassOn().GetProperty("carrier").GetProperty("nearSent").GetInt32());
        Assert.Null((await a.Drop()).Peer("Carl-PC"));   // Anna does not trust Carl, so he is nowhere on her map

        // help on: Anna hears of a token she cannot resolve (she does not trust Carl): counted, never drawn
        await s.HelpAsync(b, true);
        var heard = await a.WaitUntilStateAsync("Anna heard Bob's message", st => st.Feature("superdrop").PassOn().GetProperty("carrier").GetProperty("nearHeard").GetInt32() >= 1
            && st.Feature("superdrop").PassOn().GetProperty("strangersFar").GetInt32() >= 1, TimeSpan.FromSeconds(90));
        var drop = heard.Feature("superdrop");
        Assert.Empty(drop.PassOn().GetProperty("reached").EnumerateArray());
        Assert.Null(drop.Peer("Carl-PC"));
    }

    [Fact]
    public async Task TheDarkPicture()
    {
        await using var s = await FarRoom.StartAsync(appearance: "dark");
        await s.HelpAsync(s.B, true);
        await s.A.WaitUntilStateAsync("Carl is reached through Bob", st => st.Feature("superdrop").Peer("Carl-PC") is { } p && p.GetProperty("reachedThrough").GetString() == "Bob-PC", TimeSpan.FromSeconds(90));
        await s.A.TallAsync();
        s.A.Screenshot("w_60-reached-through-dark");
    }
}
