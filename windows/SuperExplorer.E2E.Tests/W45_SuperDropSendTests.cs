using System.Text;
using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_45 · Super Drop: send a file. Real copies of the app talk real TLS over loopback; the shared folder stands in for the network.</summary>
public class W45_SuperDropSendTests
{
    /// <summary>Two computers on one map, each with the map open and the other found.</summary>
    internal sealed class Pair(AppGroup group, Fixture network, Fixture filesA, Fixture filesB) : IAsyncDisposable
    {
        public SuperExplorerApp Sender => group[0];
        public SuperExplorerApp Receiver => group[1];
        public Fixture Network { get; } = network;
        public Fixture SenderFiles { get; } = filesA;
        public Fixture ReceiverFiles { get; } = filesB;
        public string ReceiverId = "", SenderId = "";

        public static async Task<Pair> StartAsync(IReadOnlyDictionary<string, string>? senderEnv = null, IReadOnlyDictionary<string, string>? receiverEnv = null)
        {
            var network = Network();
            var a = Fixture.Make();
            var b = Fixture.Make();
            var group = await SuperExplorerApp.LaunchManyAsync([Computer(network, a, "Anna-PC", more: senderEnv), Computer(network, b, "Office-PC", more: receiverEnv)]);
            var pair = new Pair(group, network, a, b);
            foreach (var app in group.Apps) await app.OpenMap();
            await pair.Sender.SeesExactly("Office-PC");
            await pair.Receiver.SeesExactly("Anna-PC");
            pair.ReceiverId = (await pair.Receiver.Drop()).MyId();
            pair.SenderId = (await pair.Sender.Drop()).MyId();
            return pair;
        }

        /// <summary>Picks the receiver on the sender's map and sends these files through the real command.</summary>
        public async Task SendAsync(params string[] paths)
        {
            File.WriteAllText(Path.Combine(Sender.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths }));
            await Sender.InvokeAsync("superdrop.peer:" + ReceiverId);
            await Sender.CommandAsync("superdrop.send-files");
        }

        public string Downloads => Path.Combine(Receiver.Home, "Downloads");

        public async ValueTask DisposeAsync()
        {
            await group.DisposeAsync();
            Network.Dispose();
            SenderFiles.Dispose();
            ReceiverFiles.Dispose();
        }
    }

    internal static JsonElement Last(JsonElement drop, string list) => drop.GetProperty(list).EnumerateArray().Last();

    [Fact]
    public async Task AFileIsSentAcceptedAndArrivesWithItsBytesAndItsMark()
    {
        await using var pair = await Pair.StartAsync();
        var bytes = Encoding.UTF8.GetBytes(string.Concat(Enumerable.Repeat("quarterly figures\n", 4000)));
        pair.SenderFiles.Write("Report.txt", bytes);
        await pair.SendAsync(pair.SenderFiles.At("Report.txt"));

        // the question is on the receiver's map, with who asks and what
        var els = await pair.Receiver.WaitUntilAsync("the question card", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
        Assert.Contains("Anna-PC", els.WithId("superdrop.question.map.title")!.Name);
        Assert.Contains("wants to send you a file", els.WithId("superdrop.question.map.title")!.Name);
        Assert.Contains("Report.txt", els.WithId("superdrop.question.map.items")!.Name);
        var asking = await pair.Receiver.WaitUntilStateAsync("asking", s => s.Feature("superdrop").GetProperty("incoming").GetArrayLength() == 1);
        Assert.Equal("asking", Last(asking.Feature("superdrop"), "incoming").GetProperty("state").GetString());
        Assert.False(File.Exists(Path.Combine(pair.Downloads, "Report.txt"))); // nothing is written before the answer
        pair.Receiver.Screenshot("w_45-question");

        // the sender is told it waits
        var waiting = await pair.Sender.WaitUntilAsync("waiting for the answer", e => e.Text("superdrop.status:" + pair.ReceiverId) is { } t && t.Contains("Waiting for Office-PC"));
        Assert.NotNull(waiting.WithId("superdrop.cancel:" + pair.ReceiverId));

        await pair.Receiver.ClickAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved", s => Last(s.Feature("superdrop"), "incoming").GetProperty("state").GetString() == "saved", TimeSpan.FromSeconds(30));
        var landed = Path.Combine(pair.Downloads, "Report.txt");
        Assert.Equal(bytes, File.ReadAllBytes(landed));
        using (var stream = new FileStream(landed + ":Zone.Identifier", FileMode.Open, FileAccess.Read))
            Assert.Contains("ZoneId=3", new StreamReader(stream).ReadToEnd());
        await pair.Sender.WaitUntilStateAsync("sent", s => Last(s.Feature("superdrop"), "outgoing").GetProperty("state").GetString() == "sent", TimeSpan.FromSeconds(30));
        // the card is gone and the history on both sides says what happened
        await pair.Receiver.WaitUntilAsync("no card", e => e.WithId("superdrop.question.map.accept") == null);
    }

    [Fact]
    public async Task DecliningWritesNothingAndTheSenderIsToldDeclined()
    {
        await using var pair = await Pair.StartAsync();
        pair.SenderFiles.Write("Nope.txt", "no thanks");
        await pair.SendAsync(pair.SenderFiles.At("Nope.txt"));
        await pair.Receiver.WaitForElementAsync("superdrop.question.map.decline", TimeSpan.FromSeconds(20));
        await pair.Receiver.ClickAsync("superdrop.question.map.decline");
        var els = await pair.Sender.WaitUntilAsync("declined", e => e.Text("superdrop.status:" + pair.ReceiverId) == "Declined", TimeSpan.FromSeconds(20));
        Assert.Null(els.WithId("superdrop.cancel:" + pair.ReceiverId)); // over: no Cancel
        Assert.False(File.Exists(Path.Combine(pair.Downloads, "Nope.txt")));
        pair.Sender.Screenshot("w_45-declined");
    }

    [Fact]
    public async Task TheSenderCanCancelWhileTheQuestionWaits()
    {
        await using var pair = await Pair.StartAsync();
        pair.SenderFiles.Write("Late.txt", "x");
        await pair.SendAsync(pair.SenderFiles.At("Late.txt"));
        await pair.Receiver.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(20));
        await pair.Sender.WaitForElementAsync("superdrop.cancel:" + pair.ReceiverId);
        await pair.Sender.InvokeAsync("superdrop.cancel:" + pair.ReceiverId);
        await pair.Receiver.WaitUntilAsync("the card went", e => e.WithId("superdrop.question.map.accept") == null, TimeSpan.FromSeconds(20));
        Assert.False(File.Exists(Path.Combine(pair.Downloads, "Late.txt")));
    }

    [Fact]
    public async Task ANameThatIsTakenGetsTheNextNumber()
    {
        await using var pair = await Pair.StartAsync();
        Directory.CreateDirectory(pair.Downloads);
        File.WriteAllText(Path.Combine(pair.Downloads, "Same.txt"), "mine");
        pair.SenderFiles.Write("Same.txt", "theirs");
        await pair.SendAsync(pair.SenderFiles.At("Same.txt"));
        await pair.Receiver.WaitForElementAsync("superdrop.question.map.accept", TimeSpan.FromSeconds(20));
        await pair.Receiver.ClickAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved", s => Last(s.Feature("superdrop"), "incoming").GetProperty("state").GetString() == "saved", TimeSpan.FromSeconds(30));
        Assert.Equal("mine", File.ReadAllText(Path.Combine(pair.Downloads, "Same.txt")));
        Assert.Equal("theirs", File.ReadAllText(Path.Combine(pair.Downloads, "Same 2.txt")));
    }

    [Fact]
    public async Task CtrlZTakesWhatArrivedBackOutOfDownloads()
    {
        await using var pair = await Pair.StartAsync();
        pair.SenderFiles.Write("Undo.txt", "take me back");
        await pair.SendAsync(pair.SenderFiles.At("Undo.txt"));
        await pair.Receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved", s => s.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(30));
        var landed = Path.Combine(pair.Downloads, "Undo.txt");
        Assert.True(File.Exists(landed));
        await pair.Receiver.ClickAsync("tab:0");
        await pair.Receiver.WithInputAsync(() => pair.Receiver.KeyAsync("ctrl+z"));
        await pair.Receiver.WaitUntilAsync("gone", _ => !File.Exists(landed), TimeSpan.FromSeconds(20));
    }
}
