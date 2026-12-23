using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_54 · Super Drop: send from anywhere (right-click, File menu, choose mode) and the history. The files are only ever copied.</summary>
public class W54_SuperDropSendAnywhereTests
{
    private static JsonElement Menu(AppState state) => state.Feature("contextmenu");

    private static IEnumerable<JsonElement> Flatten(JsonElement items) =>
        items.ValueKind != JsonValueKind.Array ? [] : items.EnumerateArray().SelectMany(i => new[] { i }.Concat(i.TryGetProperty("children", out var c) ? Flatten(c) : []));

    private static async Task SelectInFiles(SuperExplorerApp app, string path)
    {
        await app.ClickAsync("tab:0");
        await app.WaitForElementAsync("entry:" + path);
        await app.SelectAsync("entry:" + path);
        await app.WaitUntilStateAsync("selected", s => s.Pane.SelectedNames.SequenceEqual([Path.GetFileName(path)]));
    }

    [Fact]
    public async Task TheRightClickMenuListsComputersAndSendsACopy()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        pair.SenderFiles.Write("Plan.txt", "the plan");
        var file = pair.SenderFiles.At("Plan.txt");
        await SelectInFiles(pair.Sender, file);

        // the real menu, open, for the picture
        await pair.Sender.WithInputAsync(async () =>
        {
            await pair.Sender.RightClickAsync("entry:" + file);
            var open = await pair.Sender.WaitUntilStateAsync("the menu", s => Menu(s).GetProperty("open").GetBoolean());
            await Task.Delay(500);
            await pair.Sender.ScreenshotMenuAsync(Menu(open).GetProperty("helper").GetInt32(), "w_54-menu");
            await pair.Sender.SendAsync("contextmenu.close");
            await pair.Sender.WaitUntilStateAsync("closed", s => !Menu(s).GetProperty("open").GetBoolean());
        });
        await pair.Sender.SendAsync("contextmenu.build");
        var all = Flatten(Menu(await pair.Sender.StateAsync()).GetProperty("items")).ToList();
        Assert.Contains(all, i => i.GetProperty("id").GetString() == "superdrop.send");
        var line = all.First(i => i.GetProperty("title").GetString() == "Office-PC");
        await pair.Sender.SendAsync("contextmenu.choose", new Dictionary<string, object?> { ["line"] = line.GetProperty("id").GetString() });

        await pair.Receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("saved", s => s.Feature("superdrop").GetProperty("incoming").EnumerateArray().Any(i => i.GetProperty("state").GetString() == "saved"), TimeSpan.FromSeconds(30));
        Assert.Equal("the plan", File.ReadAllText(Path.Combine(pair.Downloads, "Plan.txt")));
        Assert.True(File.Exists(file)); // a copy: nothing moved away
    }

    [Fact]
    public async Task ChooseModeSendsToTheComputerThatIsClicked()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        pair.SenderFiles.Write("Choose.txt", "chosen");
        await SelectInFiles(pair.Sender, pair.SenderFiles.At("Choose.txt"));
        Assert.True(await pair.Sender.CommandAsync("superdrop.send-choose"));
        await pair.Sender.WaitForElementAsync("superdrop.choose.strip");
        await Task.Delay(400);
        pair.Sender.Screenshot("w_54-choose");
        await pair.Sender.InvokeAsync("superdrop.peer:" + pair.ReceiverId);
        await pair.Receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
        var state = await pair.Sender.StateAsync();
        Assert.False(state.Feature("superdrop").GetProperty("choose").GetProperty("active").GetBoolean());
    }

    [Fact]
    public async Task TheHistoryKeepsWhatHappenedAndClearAsksFirst()
    {
        await using var pair = await W45_SuperDropSendTests.Pair.StartAsync();
        pair.SenderFiles.Write("Old.txt", "old news");
        await pair.SendAsync(pair.SenderFiles.At("Old.txt"));
        await pair.Receiver.WaitUntilAsync("the question", e => e.WithId("superdrop.question.map.accept") != null, TimeSpan.FromSeconds(20));
        await pair.Receiver.InvokeAsync("superdrop.question.map.accept");
        await pair.Receiver.WaitUntilStateAsync("history", s => s.Feature("superdrop").GetProperty("history").GetArrayLength() == 1, TimeSpan.FromSeconds(30));
        await pair.Sender.WaitUntilStateAsync("history", s => s.Feature("superdrop").GetProperty("history").GetArrayLength() == 1, TimeSpan.FromSeconds(30));

        Assert.True(await pair.Receiver.CommandAsync("superdrop.show-history"));
        var els = await pair.Receiver.WaitUntilAsync("the page", e => e.Any(x => x.Id?.StartsWith("superdrop.history.what:") == true));
        var entry = (await pair.Receiver.StateAsync()).Feature("superdrop").GetProperty("history")[0];
        Assert.Equal("received", entry.GetProperty("direction").GetString());
        Assert.Contains("Old.txt", els.First(x => x.Id!.StartsWith("superdrop.history.what:")).Name);
        pair.Receiver.Screenshot("w_54-history");

        await pair.Receiver.InvokeAsync("superdrop.history.clear"); // asks first: Escape says no
        await Task.Delay(500);
        await pair.Receiver.KeyAsync("escape");
        await Task.Delay(500);
        Assert.Equal(1, (await pair.Receiver.StateAsync()).Feature("superdrop").GetProperty("history").GetArrayLength());

        await pair.Receiver.InvokeAsync("superdrop.history.show:" + entry.GetProperty("id").GetString());
        var shown = await pair.Receiver.WaitUntilStateAsync("shown", s => s.Feature("superdrop").GetProperty("historyShown").GetArrayLength() > 0);
        Assert.Contains("Old.txt", shown.Feature("superdrop").GetProperty("historyShown")[0].GetString());

    }
}
