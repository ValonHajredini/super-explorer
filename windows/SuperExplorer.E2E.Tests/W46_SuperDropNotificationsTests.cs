using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_46 · Super Drop: notifications. Under e2e nothing is ever posted to Windows: a stand-in records what would have been, and the buttons are pressed through the real entry.</summary>
public class W46_SuperDropNotificationsTests
{
    private static JsonElement Notes(AppState s) => s.Feature("superdrop").GetProperty("notifications");

    [Fact]
    public async Task AcceptOnTheToastSavesTheFileAndTheToastGoes()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        pair.SenderFiles.Write("Toast.txt", "from a toast");
        await pair.SendAsync(pair.SenderFiles.At("Toast.txt"));
        var state = await pair.Receiver.WaitUntilStateAsync("a toast", s => Notes(s).GetProperty("delivered").GetArrayLength() == 1, TimeSpan.FromSeconds(20));
        var toast = Notes(state).GetProperty("delivered")[0];
        Assert.Equal("superdrop.question", toast.GetProperty("category").GetString());
        Assert.Contains("Anna-PC", toast.GetProperty("title").GetString());
        Assert.Equal(["Accept", "Decline"], toast.GetProperty("actions").EnumerateArray().Select(a => a.GetString()).ToArray());
        Assert.Contains("Toast.txt", toast.GetProperty("body").GetString());
        Assert.False(File.Exists(Path.Combine(pair.Downloads, "Toast.txt")));

        Assert.Equal("pressed", (await pair.Receiver.SendAsync("superdrop.test.notification.accept")).GetString());
        await pair.Receiver.WaitUntilStateAsync("saved", s => s.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(30));
        Assert.Equal("from a toast", File.ReadAllText(Path.Combine(pair.Downloads, "Toast.txt")));
        var after = Notes(await pair.Receiver.StateAsync());
        Assert.Contains(toast.GetProperty("id").GetString(), after.GetProperty("removed").EnumerateArray().Select(r => r.GetString()));
        // answered through the toast, as the log says
        var answers = (await pair.Receiver.StateAsync()).Feature("superdrop").GetProperty("answers").EnumerateArray().ToList();
        Assert.Contains(answers, a => a.GetProperty("via").GetString() == "notification");
    }

    [Fact]
    public async Task DeclineOnTheToastWritesNothingAndWithdrawsTheCard()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        pair.SenderFiles.Write("No.txt", "no");
        await pair.SendAsync(pair.SenderFiles.At("No.txt"));
        await pair.Receiver.WaitUntilStateAsync("a toast", s => Notes(s).GetProperty("delivered").GetArrayLength() == 1, TimeSpan.FromSeconds(20));
        await pair.Receiver.SendAsync("superdrop.test.notification.decline");
        await pair.Sender.WaitUntilStateAsync("declined", s => s.Feature("superdrop").GetProperty("outgoing").EnumerateArray().Any(o => o.GetProperty("state").GetString() == "declined"), TimeSpan.FromSeconds(20));
        Assert.False(File.Exists(Path.Combine(pair.Downloads, "No.txt")));
        await pair.Receiver.WaitUntilAsync("the card is gone", e => e.WithId("superdrop.question.map.accept") == null);
    }

    [Fact]
    public async Task ThePermissionIsAskedOnlyByTheButtonAndDeniedMeansNoToast()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync(receiverEnv: new Dictionary<string, string> { ["SE_SUPERDROP_NOTIFICATIONS"] = "notdetermined" });
        var first = Notes(await pair.Receiver.StateAsync());
        Assert.Equal("allow", first.GetProperty("line").GetString());
        Assert.Equal(0, first.GetProperty("requests").GetInt32()); // nothing asked by itself
        await pair.Receiver.WaitForElementAsync("superdrop.notifications-allow");
        pair.Receiver.Screenshot("w_46-allow-line");
        await pair.Receiver.InvokeAsync("superdrop.notifications-allow");
        var after = Notes(await pair.Receiver.WaitUntilStateAsync("allowed", s => Notes(s).GetProperty("authorization").GetString() == "allowed"));
        Assert.Equal(1, after.GetProperty("requests").GetInt32());

        await using var denied = await W45_SuperDropSendTests.Pair.StartAsync(receiverEnv: new Dictionary<string, string> { ["SE_SUPERDROP_NOTIFICATIONS"] = "denied" });
        denied.SenderFiles.Write("Quiet.txt", "q");
        await denied.SendAsync(denied.SenderFiles.At("Quiet.txt"));
        await denied.Receiver.WaitUntilAsync("the card", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
        var d = Notes(await denied.Receiver.StateAsync());
        Assert.Equal(0, d.GetProperty("delivered").GetArrayLength()); // the question waits in the window
        Assert.Equal("denied", d.GetProperty("line").GetString());
    }
}
