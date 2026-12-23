using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_50 · Super Drop: trust a computer (a code both people compare), a "they don't match", and block. Real apps over real TLS.</summary>
public class W50_SuperDropTrustTests
{
    private static string Digits(string text) => new(text.Where(char.IsDigit).ToArray());

    private static async Task<string> CodeOn(SuperExplorerApp app, string idPrefix, string peerId) =>
        (await app.WaitUntilAsync("the code", e => e.WithId(idPrefix + ":" + peerId) != null, TimeSpan.FromSeconds(20))).WithId(idPrefix + ":" + peerId)!.Name;

    [Fact]
    public async Task BothPeoplePressTheyMatchAndTheComputerIsTrustedOnBothSides()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.trust");

        // the other side is asked, with the same six digits
        var els = await pair.Receiver.WaitUntilAsync("the request", e => e.WithId("superdrop.pair-request.map.code") != null, TimeSpan.FromSeconds(20));
        var mine = await CodeOn(pair.Sender, "superdrop.pair-code", pair.ReceiverId);
        Assert.Equal(Digits(mine), Digits(els.WithId("superdrop.pair-request.map.code")!.Name));
        pair.Receiver.Screenshot("w_50-code");
        pair.Sender.Screenshot("w_50-code-asking");

        await pair.Sender.InvokeAsync("superdrop.pair-match:" + pair.ReceiverId);
        await pair.Receiver.WaitUntilAsync("They match", e => e.WithId("superdrop.pair-request.map.match") != null);
        await pair.Receiver.InvokeAsync("superdrop.pair-request.map.match");

        await pair.Sender.WaitUntilStateAsync("trusted", s => s.Feature("superdrop").GetProperty("trust").GetProperty("trusted").EnumerateArray().Any(t => t.GetProperty("id").GetString() == pair.ReceiverId), TimeSpan.FromSeconds(20));
        await pair.Receiver.WaitUntilStateAsync("trusted", s => s.Feature("superdrop").GetProperty("trust").GetProperty("trusted").EnumerateArray().Any(t => t.GetProperty("id").GetString() == pair.SenderId), TimeSpan.FromSeconds(20));
        pair.Sender.Screenshot("w_50-trusted");
    }

    [Fact]
    public async Task TheyDontMatchTrustsNobody()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.trust");
        await pair.Receiver.WaitUntilAsync("the request", e => e.WithId("superdrop.pair-request.map.code") != null, TimeSpan.FromSeconds(20));
        await CodeOn(pair.Sender, "superdrop.pair-code", pair.ReceiverId);
        await pair.Sender.InvokeAsync("superdrop.pair-no-match:" + pair.ReceiverId);
        var note = await pair.Sender.WaitUntilAsync("the note", e => e.WithId("superdrop.pair-note:" + pair.ReceiverId) != null, TimeSpan.FromSeconds(20));
        Assert.Contains("Nothing was trusted", note.WithId("superdrop.pair-note:" + pair.ReceiverId)!.Name);
        foreach (var app in new[] { pair.Sender, pair.Receiver })
        {
            var s = await app.StateAsync();
            Assert.Empty(s.Feature("superdrop").GetProperty("trust").GetProperty("trusted").EnumerateArray());
        }
    }

    [Fact]
    public async Task ABlockedComputerIsRefusedWithoutACard()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        await pair.Receiver.InvokeAsync("superdrop.peer:" + pair.SenderId);
        await pair.Receiver.CommandAsync("superdrop.map.block");
        pair.SenderFiles.Write("a.txt", "x");
        await pair.SendAsync(pair.SenderFiles.At("a.txt"));
        await pair.Sender.WaitUntilStateAsync("refused", s => s.Feature("superdrop").GetProperty("outgoing").EnumerateArray().Any(o => o.GetProperty("state").GetString() is "failed" or "declined"), TimeSpan.FromSeconds(20));
        var r = await pair.Receiver.StateAsync();
        Assert.DoesNotContain(r.Feature("superdrop").GetProperty("incoming").EnumerateArray(), i => i.GetProperty("state").GetString() == "asking");
        Assert.DoesNotContain(pair.Receiver.Elements(), e => e.Id?.StartsWith("superdrop.question.map") == true);
    }
}
