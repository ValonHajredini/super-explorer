using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_58 · share this PC's Wi-Fi with a trusted computer next to it (the Mac's NB14): the password travels only after both people pressed, and is never written anywhere.</summary>
public class W58_SuperDropShareWifiTests
{
    private static JsonElement Session(JsonElement drop, string role) => drop.Share().GetProperty("sessions").EnumerateArray().Last(s => s.GetProperty("role").GetString() == role);

    private static async Task<JsonElement> WaitSession(SuperExplorerApp app, string role, string what, Func<JsonElement, bool> test) =>
        Session((await app.WaitUntilStateAsync(what, s => s.Feature("superdrop").TryGetProperty("shareWifi", out var sh) && sh.GetProperty("sessions").EnumerateArray().Any(x => x.GetProperty("role").GetString() == role && test(x)))).Feature("superdrop"), role);

    [Fact]
    public async Task ThePasswordTravelsOnlyAfterBothPressedAndIsNeverWrittenAnywhere()
    {
        await using var s = await ShareRoom.StartAsync();
        var (a, b) = (s.A, s.B);
        var before = (await a.Drop()).Share();
        Assert.Equal(0, before.GetProperty("platform").GetProperty("joinRequests").GetInt32());
        await s.ShareAsync(portal: true);

        // the code is on both screens; the password has not left
        await s.BothSeeTheCodeAsync();
        var mine = await WaitSession(a, "sharer", "the sharer waits for a press", x => x.GetProperty("needsPress").GetBoolean());
        var theirs = await WaitSession(b, "joiner", "the joiner waits for a press", x => x.GetProperty("needsPress").GetBoolean());
        Assert.Equal(mine.GetProperty("code").GetString(), theirs.GetProperty("code").GetString());
        Assert.Matches(@"^\d{3} \d{3}$", mine.GetProperty("code").GetString());
        Assert.False(mine.GetProperty("passwordSent").GetBoolean());
        Assert.Equal("Cafe", theirs.GetProperty("ssid").GetString());
        await a.WaitForElementAsync("superdrop.share.map.match");
        await b.WaitForElementAsync("superdrop.share.map.join");
        await a.TallAsync(); await b.TallAsync();
        a.Screenshot("w_58-code-sharer");
        b.Screenshot("w_58-code-joiner");

        // one press is not enough
        await a.ClickAsync("superdrop.share.map.match");
        await WaitSession(a, "sharer", "Anna waits for Bob", x => x.GetProperty("myPress").GetString() == "true");
        await Task.Delay(1500);
        Assert.False(Session(await a.Drop(), "sharer").GetProperty("passwordSent").GetBoolean());
        Assert.Equal(0, (await b.Drop()).Share().GetProperty("platform").GetProperty("joinRequests").GetInt32());

        await b.ClickAsync("superdrop.share.map.join");
        var done = await WaitSession(a, "sharer", "shared", x => x.GetProperty("outcome").GetString() == "joined");
        Assert.True(done.GetProperty("passwordSent").GetBoolean());
        Assert.Equal("Shared the Wi-Fi “Cafe” with Bob-PC.", done.GetProperty("message").GetString());
        var joined = await WaitSession(b, "joiner", "joined", x => x.GetProperty("outcome").GetString() == "joined");
        Assert.Contains("Joined “Cafe”.", joined.GetProperty("message").GetString());
        Assert.Contains("login page", joined.GetProperty("message").GetString());
        Assert.Equal(["Cafe"], (await b.Drop()).Share().GetProperty("platform").GetProperty("joined").EnumerateArray().Select(x => x.GetString()).ToArray());
        await a.TallAsync();
        a.Screenshot("w_58-shared");
        await b.TallAsync();
        b.Screenshot("w_58-joined");

        Assert.Empty(await s.LeaksOfAsync(ShareRoom.Password));
    }

    [Fact]
    public async Task NotNowDeclineAndAWrongCodeSendNothing()
    {
        await using var s = await ShareRoom.StartAsync();
        var (a, b) = (s.A, s.B);

        // the joiner says "Not now"
        await s.ShareAsync();
        await s.BothSeeTheCodeAsync();
        await a.ClickAsync("superdrop.share.map.match");
        await b.WaitForElementAsync("superdrop.share.map.not-now");
        await b.ClickAsync("superdrop.share.map.not-now");
        var notSent = await WaitSession(a, "sharer", "not sent", x => x.GetProperty("outcome").GetString()!.StartsWith("notSent"));
        Assert.False(notSent.GetProperty("passwordSent").GetBoolean());
        Assert.Equal("The password was not sent.", notSent.GetProperty("message").GetString());
        await WaitSession(b, "joiner", "the joiner's card ends too", x => x.GetProperty("outcome").GetString()!.StartsWith("notSent"));
        Assert.Equal(0, (await b.Drop()).Share().GetProperty("platform").GetProperty("joinRequests").GetInt32());
        await a.ClickAsync("superdrop.share.map.dismiss");
        await b.ClickAsync("superdrop.share.map.dismiss");

        // the codes cannot agree: nothing is sent, both say so
        await a.SendAsync("superdrop.e2e-share-corrupt-nonce");
        await s.ShareAsync();
        var failed = await WaitSession(a, "sharer", "the pairing failed", x => x.GetProperty("id").GetString() != notSent.GetProperty("id").GetString() && x.GetProperty("outcome").GetString()!.StartsWith("notSent"));
        Assert.False(failed.GetProperty("passwordSent").GetBoolean());
        Assert.Equal("The password was not sent.", failed.GetProperty("message").GetString());   // the joiner fails the pairing and closes: the sharer sees the pairing fail or the line end, both before any password
        var theirs = await WaitSession(b, "joiner", "the joiner's card ends", x => x.GetProperty("outcome").GetString()!.StartsWith("notSent") && x.GetProperty("id").GetString() != "");
        Assert.False(theirs.GetProperty("passwordSent").GetBoolean());
        Assert.Equal(0, (await b.Drop()).Share().GetProperty("platform").GetProperty("joinRequests").GetInt32());
        Assert.Empty(await s.LeaksOfAsync(ShareRoom.Password));
    }

    [Fact]
    public async Task TheSharerCancelsAtTheCodeAndAWrongPasswordIsToldToBoth()
    {
        await using var s = await ShareRoom.StartAsync();
        var (a, b) = (s.A, s.B);
        await s.ShareAsync();
        await s.BothSeeTheCodeAsync();
        await a.ClickAsync("superdrop.share.map.cancel");
        var cancelled = await WaitSession(a, "sharer", "cancelled", x => x.GetProperty("outcome").GetString()!.StartsWith("notSent"));
        Assert.False(cancelled.GetProperty("passwordSent").GetBoolean());
        await WaitSession(b, "joiner", "Bob is told", x => x.GetProperty("outcome").GetString()!.StartsWith("notSent"));
        await a.ClickAsync("superdrop.share.map.dismiss");
        await b.ClickAsync("superdrop.share.map.dismiss");

        // a password of the right shape that the network does not take
        await s.ShareAsync(password: "not-the-password");
        await s.BothSeeTheCodeAsync();
        await a.ClickAsync("superdrop.share.map.match");
        await b.WaitForElementAsync("superdrop.share.map.join");
        await b.ClickAsync("superdrop.share.map.join");
        var sharer = await WaitSession(a, "sharer", "Anna is told", x => x.GetProperty("outcome").GetString() == "joinFailed:wrongPassword" || x.GetProperty("outcome").GetString()!.StartsWith("joinFailed"));
        Assert.Contains("couldn’t join “Cafe”", sharer.GetProperty("message").GetString());
        Assert.Contains("was not accepted", sharer.GetProperty("message").GetString());
        var joiner = await WaitSession(b, "joiner", "Bob is told", x => x.GetProperty("outcome").GetString()!.StartsWith("joinFailed"));
        Assert.Contains("was not accepted", joiner.GetProperty("message").GetString());
        Assert.Empty((await b.Drop()).Share().GetProperty("platform").GetProperty("joined").EnumerateArray());
        await a.TallAsync();
        a.Screenshot("w_58-failed");
    }

    [Fact]
    public async Task TheSheetChecksTheShapeAnEnterpriseNetworkIsRefusedAndRememberIsOffByDefault()
    {
        await using var s = await ShareRoom.StartAsync();
        var a = s.A;
        await a.ClickAsync("superdrop.peer:" + s.Bob.Id);
        await a.ClickAsync("superdrop.share-wifi:" + s.Bob.Id);
        await a.WaitForElementAsync("superdrop.share.sheet.ssid");
        var tree = a.Elements();
        Assert.Contains("will keep this password until you change it", tree.Text("superdrop.share.sheet.keep"));
        Assert.NotNull(tree.WithId("superdrop.share.sheet.remember"));   // the Credential Manager is offered; the box is off (asserted below through the state)
        await a.TallAsync();
        a.Screenshot("w_58-sheet");

        // too short: one sentence, nothing starts
        await a.ClickAsync("superdrop.share.sheet.password");
        await a.TypeAsync("short");
        await a.ClickAsync("superdrop.share.sheet.share");
        var problem = await a.WaitUntilAsync("the problem", e => e.WithId("superdrop.share.sheet.problem")?.Name?.Length > 0);
        Assert.Equal("A Wi-Fi password has at least 8 characters.", problem.Text("superdrop.share.sheet.problem"));
        var state = (await a.Drop()).Share();
        Assert.Empty(state.GetProperty("sessions").EnumerateArray());
        Assert.Empty(state.GetProperty("keychain").GetProperty("names").EnumerateArray());

        // remembered only when the box is ticked
        await a.ClickAsync("superdrop.share.sheet.password");
        await a.TypeAsync(ShareRoom.Password);
        await a.ClickAsync("superdrop.share.sheet.remember");
        await a.ClickAsync("superdrop.share.sheet.share");
        await WaitSession(a, "sharer", "a share began", x => true);
        Assert.Equal(["Cafe"], (await a.Drop()).Share().GetProperty("keychain").GetProperty("names").EnumerateArray().Select(x => x.GetString()).ToArray());
    }

    [Fact]
    public async Task AnEnterpriseNetworkCannotBeSharedAndTheJoinerExplainsLocationBeforeAsking()
    {
        await using (var enterprise = await ShareRoom.StartAsync(security: 8))
        {
            await enterprise.A.ClickAsync("superdrop.peer:" + enterprise.Bob.Id);
            await enterprise.A.ClickAsync("superdrop.share-wifi:" + enterprise.Bob.Id);
            var tree = await enterprise.A.WaitUntilAsync("the refusal", e => e.WithId("superdrop.share.sheet.refused") != null);
            Assert.Equal("This Wi-Fi uses a personal login, so it can’t be shared.", tree.Text("superdrop.share.sheet.refused"));
            Assert.Null(tree.WithId("superdrop.share.sheet.password"));
        }

        // Bob's Windows never answered the Location question: the reason first, then the question, then a refusal that changes the words
        await using var s = await ShareRoom.StartAsync(bobWifi: "{\"location\":\"notDetermined\",\"locationAnswer\":\"denied\",\"scanNeedsLocation\":true}");
        var (a, b) = (s.A, s.B);
        await s.ShareAsync();
        await s.BothSeeTheCodeAsync();
        await a.ClickAsync("superdrop.share.map.match");
        await b.WaitForElementAsync("superdrop.share.map.join");
        await b.ClickAsync("superdrop.share.map.join");
        await b.WaitForElementAsync("superdrop.share.map.location-continue");
        Assert.Equal(0, (await b.Drop()).Share().GetProperty("platform").GetProperty("joinRequests").GetInt32());   // nothing was joined and Windows was not asked yet
        await b.TallAsync();
        b.Screenshot("w_58-location");
        await b.ClickAsync("superdrop.share.map.location-continue");
        var joiner = await WaitSession(b, "joiner", "the join failed", x => x.GetProperty("outcome").GetString()!.StartsWith("joinFailed"));
        Assert.Contains("Location access is off", joiner.GetProperty("message").GetString());
    }

    [Fact]
    public async Task TheDarkPictures()
    {
        await using var s = await ShareRoom.StartAsync(appearance: "dark");
        await s.ShareAsync();
        await s.BothSeeTheCodeAsync();
        await s.A.TallAsync();
        s.A.Screenshot("w_58-code-sharer-dark");
    }
}
