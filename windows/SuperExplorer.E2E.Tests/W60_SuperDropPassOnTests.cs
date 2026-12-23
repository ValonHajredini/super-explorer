using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_60 · a computer out of reach is seen through another (the Mac's NB16, the part that carries): "Reached through NAME", the layout learns its distance, strangers are only counted.</summary>
public class W60_SuperDropPassOnTests
{
    [Fact]
    public async Task ACarlOutOfReachIsSeenThroughBob()
    {
        await using var s = await FarRoom.StartAsync();
        var (a, b) = (s.A, s.B);
        Assert.True((await a.Drop()).PassOn().GetProperty("exchangeAvailable").GetBoolean());

        // Bob helps: Carl appears on Anna's map, grey, through Bob (one step)
        await s.HelpAsync(b, true);
        var seen = await a.WaitUntilStateAsync("Carl is reached through Bob", st => st.Feature("superdrop").Peer("Carl-PC") is { } p && p.GetProperty("reachedThrough").GetString() == "Bob-PC", TimeSpan.FromSeconds(90));
        var drop = seen.Feature("superdrop");
        var reached = drop.PassOn().GetProperty("reached").EnumerateArray().Single();
        Assert.Equal(s.Carl.Id, reached.GetProperty("id").GetString());
        Assert.Equal("Bob-PC", reached.GetProperty("via").GetString());
        Assert.Equal(1, reached.GetProperty("steps").GetInt32());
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

    // ---- the sealed question, the answer and the ticket (§23.5–§23.9)

    private static async Task<(FarRoom s, string file)> ReadyAsync(string addresses = "loopback", string name = "Report.txt", string text = "quarterly figures")
    {
        var s = await FarRoom.StartAsync(addresses: addresses);
        await s.HelpAsync(s.B, true);
        await s.HelpAsync(s.A, true);
        await s.HelpAsync(s.C, true);
        await s.A.WaitUntilStateAsync("Carl is reached through Bob", st => st.Feature("superdrop").Peer("Carl-PC") is { } p && p.GetProperty("reachedThrough").GetString() == "Bob-PC", TimeSpan.FromSeconds(90));
        await s.C.WaitUntilStateAsync("Anna is reached through Bob", st => st.Feature("superdrop").Peer("Anna-PC") is { } p && p.GetProperty("reachedThrough").GetString() == "Bob-PC", TimeSpan.FromSeconds(90));
        s.Room.Files.Write(name, text);
        return (s, s.Room.Files.At(name));
    }

    private static async Task SendToCarlAsync(FarRoom s, string file)
    {
        await s.A.WaitUntilStateAsync("Carl can be asked", st => st.Feature("superdrop").Peer("Carl-PC") is { } p && p.GetProperty("canSend").GetBoolean(), TimeSpan.FromSeconds(60));
        // the click and the command are repeated until the send exists (a map redraw may swallow the first press)
        for (var attempt = 0; attempt < 4; attempt++)
        {
            File.WriteAllText(Path.Combine(s.Anna.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { file } }));
            await s.A.InvokeAsync("superdrop.peer:" + s.Carl.Id);
            await s.A.CommandAsync("superdrop.send-files");
            for (var i = 0; i < 20; i++)
            {
                if ((await s.A.StateAsync()).Feature("superdrop").GetProperty("outgoing").GetArrayLength() > 0) return;
                await Task.Delay(500);
            }
        }
    }

    private static JsonElement Ex(JsonElement drop) => drop.PassOn().GetProperty("exchange");

    [Fact]
    public async Task AQuestionThroughBobIsAnsweredAndTheFileComesOverTheNetworkWithNoSecondQuestion()
    {
        var (s, file) = await ReadyAsync();
        await using var _ = s;
        await SendToCarlAsync(s, file);
        System.Collections.Generic.IEnumerable<UIElement> els;
        try { els = await s.C.WaitUntilAsync("the card on Carl", e => e.WithId("superdrop.passon.card.accept") != null, TimeSpan.FromSeconds(60)); }
        catch
        {
            var dump = new { a = (await s.A.StateAsync()).Feature("superdrop").PassOn().ToString(), aPeer = ((await s.A.StateAsync()).Feature("superdrop").Peer("Carl-PC")?.ToString() ?? "none"), aOut = (await s.A.StateAsync()).Feature("superdrop").GetProperty("outgoing").ToString(), b = (await s.B.StateAsync()).Feature("superdrop").PassOn().ToString(), c = (await s.C.StateAsync()).Feature("superdrop").PassOn().ToString(), cBt = (await s.C.StateAsync()).Feature("superdrop").Bt().ToString() };
            File.WriteAllText("C:/Users/hajre/AppData/Local/Temp/w60dump.json", JsonSerializer.Serialize(dump));
            throw;
        }
        Assert.Contains("Anna-PC", els.WithId("superdrop.passon.card.title")!.Name);
        Assert.Contains("Report.txt", els.WithId("superdrop.passon.card.title")!.Name);
        // Bob, in between, shows nothing and is asked nothing
        var bob = await s.B.StateAsync();
        Assert.Empty(bob.Feature("superdrop").GetProperty("incoming").EnumerateArray());
        Assert.DoesNotContain(s.B.Elements(), e => e.Id?.StartsWith("superdrop.passon.card") == true || e.Id?.StartsWith("superdrop.question") == true);
        Assert.Equal(0, Ex(bob.Feature("superdrop")).GetProperty("questionsGot").GetInt32());
        Assert.True(Ex(bob.Feature("superdrop")).GetProperty("passedOn").GetInt32() >= 1);
        s.C.Screenshot("w_60-question-through-bob");

        await s.C.ClickAsync("superdrop.passon.card.accept");
        var done = await s.C.WaitUntilStateAsync("saved", st => st.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(60));
        Assert.Equal("quarterly figures", File.ReadAllText(Path.Combine(s.C.Home, "Downloads", "Report.txt")));
        await s.A.WaitUntilStateAsync("sent", st => st.Feature("superdrop").GetProperty("outgoing").EnumerateArray().Any(o => o.GetProperty("state").GetString() == "sent"), TimeSpan.FromSeconds(60));
        // the ticket was made once, spent once, and no second card ever stood on Carl
        var cx = Ex((await s.C.StateAsync()).Feature("superdrop"));
        Assert.Equal(1, cx.GetProperty("ticketsMade").GetInt32());
        Assert.Equal(1, cx.GetProperty("ticketsSpent").GetInt32());
        Assert.Empty(done.Feature("superdrop").GetProperty("incoming").EnumerateArray().Where(i => i.GetProperty("question").GetProperty("answered").GetString() == "accept" && i.GetProperty("question").GetProperty("via").GetString() != "automatic"));
    }

    [Fact]
    public async Task DecliningSendsNothingAndAnnaIsToldNo()
    {
        var (s, file) = await ReadyAsync(name: "Nope.txt", text: "no");
        await using var _ = s;
        await SendToCarlAsync(s, file);
        await s.C.WaitForElementAsync("superdrop.passon.card.decline", TimeSpan.FromSeconds(90));
        await s.C.ClickAsync("superdrop.passon.card.decline");
        await s.A.WaitUntilStateAsync("declined", st => st.Feature("superdrop").GetProperty("outgoing").EnumerateArray().Any(o => o.GetProperty("state").GetString() == "declined"), TimeSpan.FromSeconds(60));
        Assert.False(File.Exists(Path.Combine(s.C.Home, "Downloads", "Nope.txt")));
        Assert.Equal(0, Ex((await s.C.StateAsync()).Feature("superdrop")).GetProperty("ticketsMade").GetInt32());
    }

    [Fact]
    public async Task WithNoNetworkRoadBothSidesSayItAndNothingIsSent()
    {
        var (s, file) = await ReadyAsync(addresses: "none", name: "Far.txt", text: "far");
        await using var _ = s;
        await SendToCarlAsync(s, file);
        await s.C.WaitForElementAsync("superdrop.passon.card.accept", TimeSpan.FromSeconds(90));
        await s.C.ClickAsync("superdrop.passon.card.accept");
        var sentence = "There’s no network between this PC and Anna-PC, so nothing was sent.";
        await s.C.WaitUntilAsync("Carl says it", e => e.Text("superdrop.passon.sentence") == sentence, TimeSpan.FromSeconds(30));
        var a = await s.A.WaitUntilStateAsync("Anna is told", st => st.Feature("superdrop").GetProperty("outgoing").EnumerateArray().Any(o => o.GetProperty("state").GetString() == "failed" && (o.GetProperty("reason").GetString() ?? "").Contains("There’s no network between this PC and Carl-PC")), TimeSpan.FromSeconds(60));
        Assert.False(File.Exists(Path.Combine(s.C.Home, "Downloads", "Far.txt")));
        Assert.Equal(0, Ex((await s.C.StateAsync()).Feature("superdrop")).GetProperty("ticketsMade").GetInt32());
        s.C.Screenshot("w_60-no-network");
    }

    [Fact]
    public async Task ATicketIsSpentOnceAndOnlyForItsSenderAndItsItems()
    {
        var (s, file) = await ReadyAsync(name: "Once.txt", text: "once");
        await using var _ = s;
        await SendToCarlAsync(s, file);
        await s.C.WaitForElementAsync("superdrop.passon.card.accept", TimeSpan.FromSeconds(90));
        await s.C.ClickAsync("superdrop.passon.card.accept");
        await s.C.WaitUntilStateAsync("saved", st => st.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(60));
        // the ticket was spent by the real offer; now present it again, for other items and as another sender
        foreach (var (mode, want) in new[] { ("again", "refused"), ("other", "refused"), ("sender", "refused") })
        {
            await s.C.SendAsync("superdrop.e2e-passon-ticket", new Dictionary<string, object?> { ["mode"] = mode });
            var probe = Ex((await s.C.StateAsync()).Feature("superdrop")).GetProperty("ticketProbe").GetString();
            Assert.Equal($"{mode}:{want}", probe);
        }
    }

    [Fact]
    public async Task ABlockedSenderNeverDisturbsAndABusyRelayShowsNothing()
    {
        var (s, file) = await ReadyAsync(name: "Blocked.txt", text: "blocked");
        await using var _ = s;
        await s.C.InvokeAsync("superdrop.peer:" + s.Anna.Id);
        await s.C.CommandAsync("superdrop.map.block");
        await SendToCarlAsync(s, file);
        await s.A.WaitUntilStateAsync("Anna asked", st => Ex(st.Feature("superdrop")).GetProperty("questionsSent").GetInt32() + st.Feature("superdrop").GetProperty("outgoing").GetArrayLength() >= 1, TimeSpan.FromSeconds(30));
        // judged over readings, not seconds: Carl never shows a card, never counts a question as shown, Bob shows nothing either
        for (var i = 0; i < 12; i++)
        {
            await Task.Delay(1500);
            var c = await s.C.StateAsync();
            Assert.DoesNotContain(s.C.Elements(), e => e.Id?.StartsWith("superdrop.passon.card") == true || e.Id?.StartsWith("superdrop.question") == true);
            Assert.Empty(Ex(c.Feature("superdrop")).GetProperty("asked").EnumerateArray());
            Assert.Empty(c.Feature("superdrop").GetProperty("incoming").EnumerateArray());
        }
        var b = await s.B.StateAsync();
        Assert.Empty(b.Feature("superdrop").GetProperty("incoming").EnumerateArray());
        Assert.Equal(0, Ex(b.Feature("superdrop")).GetProperty("asking").GetInt32());
        Assert.False(File.Exists(Path.Combine(s.C.Home, "Downloads", "Blocked.txt")));
    }
}
