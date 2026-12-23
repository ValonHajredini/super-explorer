using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_47 and w_48 · Super Drop: a folder with a tree in it is one transfer, and names Windows cannot hold are changed and said so on both sides.</summary>
public class W47_SuperDropFolderTests
{
    [Fact]
    public async Task AFolderArrivesAsOneTransferWithItsWholeTree()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        var root = pair.SenderFiles.Path + @"\Photos";
        Directory.CreateDirectory(root + @"\2026\June");
        Directory.CreateDirectory(root + @"\empty");
        File.WriteAllText(root + @"\a.txt", "alpha");
        File.WriteAllText(root + @"\2026\b.txt", "bravo");
        File.WriteAllBytes(root + @"\2026\June\c.bin", Enumerable.Range(0, 70000).Select(i => (byte)(i % 251)).ToArray());
        File.WriteAllText(root + @"\.hidden", "dot");
        File.WriteAllText(pair.Sender.UserData + @"\e2e-superdrop-pick.json", JsonSerializer.Serialize(new { paths = new[] { root } }));
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.send-files");

        var els = await pair.Receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
        Assert.Contains("8 items", els.WithId("superdrop.question.map.title")!.Name); // the folder, its three folders and four files
        pair.Receiver.Screenshot("w_47-question");
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        var done = await pair.Receiver.WaitUntilStateAsync("saved", s => s.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(60));

        var landed = Path.Combine(pair.Downloads, "Photos");
        Assert.Equal("alpha", File.ReadAllText(landed + @"\a.txt"));
        Assert.Equal("bravo", File.ReadAllText(landed + @"\2026\b.txt"));
        Assert.Equal(File.ReadAllBytes(root + @"\2026\June\c.bin"), File.ReadAllBytes(landed + @"\2026\June\c.bin"));
        Assert.True(Directory.Exists(landed + @"\empty"));
        Assert.Equal("dot", File.ReadAllText(landed + @"\.hidden")); // a nested name keeps its dot
        Assert.Single(done.Feature("superdrop").GetProperty("incoming").EnumerateArray()); // one transfer, not four
        // every file of the tree carries the mark of the internet, like a download
        Assert.True(File.Exists(landed + @"\2026\June\c.bin:Zone.Identifier"));
        // and a second send of the same folder takes the next free name
        File.WriteAllText(pair.Sender.UserData + @"\e2e-superdrop-pick.json", JsonSerializer.Serialize(new { paths = new[] { root } }));
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.send-files");
        await pair.Receiver.WaitUntilAsync("the second question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(30));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved twice", s => s.Feature("superdrop").GetProperty("incoming").EnumerateArray().Count(i => i.GetProperty("state").GetString() == "saved") == 2, TimeSpan.FromSeconds(60));
        Assert.True(Directory.Exists(Path.Combine(pair.Downloads, "Photos 2")));
    }

    [Fact]
    public async Task ANameWindowsCannotHoldIsChangedAndBothSidesSayWhat()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        // a file named CON cannot be made by Explorer; the extended path can
        var path = @"\\?\" + pair.SenderFiles.Path + @"\CON.txt";
        File.WriteAllText(path, "reserved");
        try {
        File.WriteAllText(pair.Sender.UserData + @"\e2e-superdrop-pick.json", JsonSerializer.Serialize(new { paths = new[] { pair.SenderFiles.Path + @"\CON.txt" } }));
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Sender.CommandAsync("superdrop.send-files");
        var els = await pair.Receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(30));
        Assert.NotNull(els.WithId("superdrop.question.map.names")); // "1 name will be changed to fit this PC"
        pair.Receiver.Screenshot("w_48-names-question");
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved", s => s.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(30));
        Assert.True(File.Exists(Path.Combine(pair.Downloads, "CON_.txt")));
        var sender = await pair.Sender.WaitUntilAsync("the sender is told", e => e.WithId("superdrop.names.show:" + pair.ReceiverId) != null, TimeSpan.FromSeconds(30));
        var names = (await pair.Sender.StateAsync()).Feature("superdrop").GetProperty("outgoing").EnumerateArray().Last().GetProperty("names");
        Assert.Contains("CON_.txt", names.ToString());
        pair.Sender.Screenshot("w_48-names-sender");
        } finally { File.Delete(path); }
    }
}
